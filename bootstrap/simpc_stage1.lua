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
local v355 = R.list("","",R.num("1"),R.num("1"))
local v356 = ""
local v357 = R.list()
local v358 = false
v296 = R.fn("set_source_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v359 = R.patternArg(A,K,0,"name")

do
v356 = R.assign(v356,v359)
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
v355 = R.assign(v355,R.list("","",R.num("1"),R.num("1")))
v356 = R.assign(v356,"")
v357 = R.assign(v357,R.list())
v358 = R.assign(v358,false)
do return R["None"] end

end
return R.None
end end
error("no matching clause for parser_clear") end)
v295["parser_clear"] = v297
v298 = R.fn("add_diagnostic",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"file","line","col","msg"},false,false) then
local v360 = R.patternArg(A,K,0,"file")
local v361 = R.patternArg(A,K,1,"line")
local v362 = R.patternArg(A,K,2,"col")
local v363 = R.patternArg(A,K,3,"msg")

do
local v364 = R.list(v360,v361,v362,v363)
if R.bin(">",R.call(P["len"],v357),R.num("0")) then
local v365 = R.get(v357,R.bin("-",R.call(P["len"],v357),R.num("1")))
if (((R.bin("==",R.get(v365,R.num("0")),v360) and R.bin("==",R.get(v365,R.num("1")),v361)) and R.bin("==",R.get(v365,R.num("2")),v362)) and R.bin("==",R.get(v365,R.num("3")),v363)) then
do return R["None"] end
end
end
R.call(P["push_back"],v357,v364)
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
do return R.call(P["len"],v357) end

end
return R.None
end end
error("no matching clause for parser_error_count") end)
v295["parser_error_count"] = v299
v300 = R.fn("parser_errors",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return v357 end

end
return R.None
end end
error("no matching clause for parser_errors") end)
v295["parser_errors"] = v300
v301 = R.fn("print_parser_diagnostics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
for v366 in R.iter(v357) do
if true then
local v367 = v366

if R.bin("!=",R.get(v367,R.num("0")),"") then
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",R.get(v367,R.num("0"))),":"),R.call(R["str"],R.get(v367,R.num("1")))),":"),R.call(R["str"],R.get(v367,R.num("2")))),": "),R.get(v367,R.num("3"))))
else
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",R.call(R["str"],R.get(v367,R.num("1")))),":"),R.call(R["str"],R.get(v367,R.num("2")))),": "),R.get(v367,R.num("3"))))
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
local v368 = R.patternArg(A,K,0,"msg")

do
local v369 = v355
local v370 = R.num("1")
local v371 = R.num("1")
if (R.bin(">",R.call(P["len"],v369),R.num("3")) and R.bin(">",R.get(v369,R.num("2")),R.num("0"))) then
v370 = R.assign(v370,R.get(v369,R.num("2")))
v371 = R.assign(v371,R.get(v369,R.num("3")))
end
R.call(v298,v356,v370,v371,v368)
v358 = R.assign(v358,true)
do return R["None"] end

end
return R.None
end end
error("no matching clause for pfail") end)
v295["pfail"] = v302
v303 = R.fn("fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v372 = R.patternArg(A,K,0,"msg")

do
R.call(v302,v372)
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
local v373 = R.patternArg(A,K,0,"ps")

do
if v358 then
do return R.list("eof","",R.num("0"),R.num("0")) end
end
local v374 = R.get(v373,R.num("0"))
local v375 = R.get(v373,R.num("1"))
if R.bin("<",v375,R.call(P["len"],v374)) then
local v376 = R.get(v374,v375)
v355 = R.assign(v355,v376)
do return v376 end
end
v355 = R.assign(v355,R.list("eof","",R.num("0"),R.num("0")))
do return R.list("eof","",R.num("0"),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk") end)
v295["tk"] = v304
v305 = R.fn("tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v377 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v304,v377),R.num("1")) end

end
return R.None
end end
error("no matching clause for tt") end)
v295["tt"] = v305
v306 = R.fn("tk_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v378 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v304,v378),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk_kind") end)
v295["tk_kind"] = v306
v307 = R.fn("next_tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v379 = R.patternArg(A,K,0,"ps")

do
local v380 = R.get(v379,R.num("0"))
local v381 = R.bin("+",R.get(v379,R.num("1")),R.num("1"))
if R.bin("<",v381,R.call(P["len"],v380)) then
do return R.get(R.get(v380,v381),R.num("1")) end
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
local v382 = R.patternArg(A,K,0,"ps")
local v383 = R.patternArg(A,K,1,"offset")

do
local v384 = R.get(v382,R.num("0"))
local v385 = R.bin("+",R.get(v382,R.num("1")),v383)
if R.bin("<",v385,R.call(P["len"],v384)) then
do return R.get(v384,v385) end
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
local v386 = R.patternArg(A,K,0,"ps")

do
if (not v358) then
R.set(v386,R.num("1"),R.bin("+",R.get(v386,R.num("1")),R.num("1")))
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
local v387 = R.patternArg(A,K,0,"ps")
local v388 = R.patternArg(A,K,1,"text")

do
if v358 then
do return false end
end
if R.bin("==",R.call(v305,v387),v388) then
R.call(v309,v387)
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
local v389 = R.patternArg(A,K,0,"ps")

do
local v390 = R.call(v304,v389)
if R.bin("==",R.get(v390,R.num("0")),"nl") then
do return "newline" end
end
if R.bin("==",R.get(v390,R.num("0")),"eof") then
do return "end of file" end
end
if R.bin("==",R.get(v390,R.num("1")),"") then
do return R.get(v390,R.num("0")) end
end
do return R.get(v390,R.num("1")) end

end
return R.None
end end
error("no matching clause for token_label") end)
v295["token_label"] = v311
v312 = R.fn("need",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v391 = R.patternArg(A,K,0,"ps")
local v392 = R.patternArg(A,K,1,"text")

do
if v358 then
do return R["None"] end
end
if (not R.call(v310,v391,v392)) then
R.call(v302,R.bin("+",R.bin("+",R.bin("+","expected ",v392)," got "),R.call(v311,v391)))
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
local v393 = R.patternArg(A,K,0,"ps")
local v394 = R.patternArg(A,K,1,"kind")

do
if v358 then
do return R["None"] end
end
if R.bin("!=",R.call(v306,v393),v394) then
R.call(v302,R.bin("+",R.bin("+",R.bin("+","expected ",v394)," token got "),R.call(v311,v393)))
end
R.call(v309,v393)
do return R["None"] end

end
return R.None
end end
error("no matching clause for need_kind") end)
v295["need_kind"] = v313
v314 = R.fn("end_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v395 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v306,v395),"nl") then
R.call(v309,v395)
elseif (R.bin(">",R.call(P["len"],v395),R.num("2")) and R.get(v395,R.num("2"))) then
R.set(v395,R.num("2"),false)
else
R.call(v313,v395,"nl")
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
local v396 = R.patternArg(A,K,0,"s")

do
local v397 = R.num("1")
local v398 = R.call(P["len"],v396)
while (R.bin("<=",v397,v398) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v396,v397),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v396,v397),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v396,v397),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v396,v397),R.num("13")))) do
v397 = R.assign(v397,R.bin("+",v397,R.num("1")))
end
while (R.bin(">=",v398,v397) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v396,v398),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v396,v398),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v396,v398),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v396,v398),R.num("13")))) do
v398 = R.assign(v398,R.bin("-",v398,R.num("1")))
end
if R.bin("<",v398,v397) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v396,v397,v398) end

end
return R.None
end end
error("no matching clause for trim_doc") end)
v295["trim_doc"] = v315
v316 = R.fn("pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v399 = R.patternArg(A,K,0,"ps")

do
if R.bin(">",R.call(P["len"],v399),R.num("4")) then
do return R.get(v399,R.num("4")) end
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
local v400 = R.patternArg(A,K,0,"ps")
local v401 = R.patternArg(A,K,1,"text")

do
while R.bin("<=",R.call(P["len"],v400),R.num("4")) do
R.call(P["push_back"],v400,"")
end
R.set(v400,R.num("4"),v401)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_pending_doc") end)
v295["set_pending_doc"] = v317
v318 = R.fn("clear_pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v402 = R.patternArg(A,K,0,"ps")

do
while R.bin("<=",R.call(P["len"],v402),R.num("4")) do
R.call(P["push_back"],v402,"")
end
R.set(v402,R.num("4"),"")
do return R["None"] end

end
return R.None
end end
error("no matching clause for clear_pending_doc") end)
v295["clear_pending_doc"] = v318
v319 = R.fn("prec",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"oper"},false,false) then
local v403 = R.patternArg(A,K,0,"oper")

do
if (R.bin("==",v403,"or") or R.bin("==",v403,"||")) then
do return R.num("1") end
end
if (R.bin("==",v403,"and") or R.bin("==",v403,"&&")) then
do return R.num("2") end
end
if (((((R.bin("==",v403,"==") or R.bin("==",v403,"!=")) or R.bin("==",v403,"<")) or R.bin("==",v403,"<=")) or R.bin("==",v403,">")) or R.bin("==",v403,">=")) then
do return R.num("3") end
end
if (R.bin("==",v403,"+") or R.bin("==",v403,"-")) then
do return R.num("4") end
end
if ((R.bin("==",v403,"*") or R.bin("==",v403,"/")) or R.bin("==",v403,"%")) then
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
local v404 = R.patternArg(A,K,0,"ps")
local v405 = R.patternArg(A,K,1,"start_pos")

do
local v406 = R.get(v404,R.num("0"))
local v407 = v405
local v408 = R.num("0")
local v409 = R.call(P["len"],v406)
while R.bin("<",v407,v409) do
local v410 = R.get(R.get(v406,v407),R.num("0"))
if R.bin("==",v410,"eof") then
break
end
if R.bin("==",v410,"nl") then
if R.bin("==",v408,R.num("0")) then
v407 = R.assign(v407,R.bin("+",v407,R.num("1")))
if (R.bin("<",v407,v409) and R.bin("==",R.get(R.get(v406,v407),R.num("0")),"indent")) then
v408 = R.assign(v408,R.num("1"))
v407 = R.assign(v407,R.bin("+",v407,R.num("1")))
else
break
end
else
v407 = R.assign(v407,R.bin("+",v407,R.num("1")))
end
elseif R.bin("==",v410,"indent") then
v408 = R.assign(v408,R.bin("+",v408,R.num("1")))
v407 = R.assign(v407,R.bin("+",v407,R.num("1")))
elseif R.bin("==",v410,"dedent") then
if R.bin("==",v408,R.num("0")) then
break
end
v408 = R.assign(v408,R.bin("-",v408,R.num("1")))
v407 = R.assign(v407,R.bin("+",v407,R.num("1")))
if R.bin("==",v408,R.num("0")) then
break
end
else
v407 = R.assign(v407,R.bin("+",v407,R.num("1")))
end
end
R.set(v404,R.num("1"),v407)
v358 = R.assign(v358,false)
do return R["None"] end

end
return R.None
end end
error("no matching clause for recover_statement") end)
v295["recover_statement"] = v320
v321 = R.fn("parse_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v411 = R.patternArg(A,K,0,"ps")

do
local v412 = R.list()
while R.bin("!=",R.call(v306,v411),"eof") do
if R.bin("==",R.call(v306,v411),"nl") then
R.call(v309,v411)
elseif R.bin("==",R.call(v306,v411),"doc") then
R.call(v317,v411,R.call(v315,R.get(R.call(v304,v411),R.num("1"))))
R.call(v309,v411)
else
local v413 = R.get(v411,R.num("1"))
local v414 = R.call(v343,v411)
if v358 then
R.call(v318,v411)
R.call(v320,v411,v413)
else
R.call(P["push_back"],v412,v414)
R.call(v318,v411)
end
end
end
do return v412 end

end
return R.None
end end
error("no matching clause for parse_program") end)
v295["parse_program"] = v321
v322 = R.fn("parse_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v415 = R.patternArg(A,K,0,"ps")

do
R.call(v313,v415,"nl")
R.call(v313,v415,"indent")
local v416 = R.list()
while (R.bin("!=",R.call(v306,v415),"dedent") and R.bin("!=",R.call(v306,v415),"eof")) do
if R.bin("==",R.call(v306,v415),"nl") then
R.call(v309,v415)
elseif R.bin("==",R.call(v306,v415),"doc") then
R.call(v317,v415,R.call(v315,R.get(R.call(v304,v415),R.num("1"))))
R.call(v309,v415)
else
local v417 = R.get(v415,R.num("1"))
local v418 = R.call(v343,v415)
if v358 then
R.call(v318,v415)
R.call(v320,v415,v417)
else
R.call(P["push_back"],v416,v418)
R.call(v318,v415)
end
end
end
R.call(v313,v415,"dedent")
do return v416 end

end
return R.None
end end
error("no matching clause for parse_block") end)
v295["parse_block"] = v322
v323 = R.fn("parse_if",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v419 = R.patternArg(A,K,0,"ps")

do
if v358 then
do return R.list("error") end
end
R.call(v309,v419)
local v420 = R.list()
local v421 = R.call(v344,v419)
R.call(v312,v419,":")
local v422 = R.call(v322,v419)
R.call(P["push_back"],v420,R.list(v421,v422))
while R.bin("==",R.call(v305,v419),"elif") do
R.call(v309,v419)
local v423 = R.call(v344,v419)
R.call(v312,v419,":")
local v424 = R.call(v322,v419)
R.call(P["push_back"],v420,R.list(v423,v424))
end
local v425 = R.list()
if R.bin("==",R.call(v305,v419),"else") then
R.call(v309,v419)
R.call(v312,v419,":")
v425 = R.assign(v425,R.call(v322,v419))
end
do return R.list("if",v420,v425) end

end
return R.None
end end
error("no matching clause for parse_if") end)
v295["parse_if"] = v323
v324 = R.fn("parse_while",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v426 = R.patternArg(A,K,0,"ps")

do
if v358 then
do return R.list("error") end
end
R.call(v309,v426)
local v427 = R.call(v344,v426)
R.call(v312,v426,":")
local v428 = R.call(v322,v426)
do return R.list("while",v427,v428) end

end
return R.None
end end
error("no matching clause for parse_while") end)
v295["parse_while"] = v324
v325 = R.fn("parse_pattern_multi",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v429 = R.patternArg(A,K,0,"ps")

do
if v358 then
do return R.list("pwild") end
end
local v430 = R.call(v328,v429)
if (not R.call(v310,v429,",")) then
do return v430 end
end
local v431 = R.list(v430)
while true do
if v358 then
break
end
R.call(P["push_back"],v431,R.call(v328,v429))
if (not R.call(v310,v429,",")) then
break
end
end
do return R.list("ptuple",v431) end

end
return R.None
end end
error("no matching clause for parse_pattern_multi") end)
v295["parse_pattern_multi"] = v325
v326 = R.fn("parse_for",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v432 = R.patternArg(A,K,0,"ps")
local v433 = R.patternArg(A,K,1,"kind")

do
if v358 then
do return R.list("error") end
end
R.call(v309,v432)
local v434 = R.call(v325,v432)
R.call(v312,v432,"in")
local v435 = R.call(v344,v432)
R.call(v312,v432,":")
local v436 = R.call(v322,v432)
if R.bin("==",v433,"efor") then
do return R.list("for",v434,v435,v436,true) end
end
do return R.list("for",v434,v435,v436,false) end

end
return R.None
end end
error("no matching clause for parse_for") end)
v295["parse_for"] = v326
v327 = R.fn("parse_map_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","typ"},false,false) then
local v437 = R.patternArg(A,K,0,"ps")
local v438 = R.patternArg(A,K,1,"typ")

do
local v439 = R.list()
local v440 = R.list()
if (not R.call(v310,v437,"}")) then
while true do
if v358 then
break
end
local v441 = R.call(v304,v437)
local v442 = R.get(v441,R.num("0"))
local v443 = R.get(v441,R.num("1"))
if R.bin("==",v442,"atom") then
R.call(v309,v437)
local v444 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v443,R.num("2"),R.call(P["len"],v443))
R.call(P["push_back"],v439,R.list("atom",v444))
if R.call(v310,v437,":") then
R.call(P["push_back"],v440,R.call(v328,v437))
else
R.call(P["push_back"],v440,R.list("pvar",v444))
end
elseif R.bin("==",v442,"str") then
R.call(v309,v437)
R.call(P["push_back"],v439,R.list("str",v443))
R.call(v312,v437,":")
R.call(P["push_back"],v440,R.call(v328,v437))
elseif R.bin("==",v443,"[") then
R.call(v309,v437)
local v445 = R.call(v344,v437)
R.call(v312,v437,"]")
R.call(v312,v437,":")
R.call(P["push_back"],v439,v445)
R.call(P["push_back"],v440,R.call(v328,v437))
elseif R.bin("==",v442,"name") then
R.call(v309,v437)
R.call(P["push_back"],v439,R.list("atom",v443))
if R.call(v310,v437,":") then
R.call(P["push_back"],v440,R.call(v328,v437))
else
R.call(P["push_back"],v440,R.list("pvar",v443))
end
else
R.call(v302,R.bin("+","bad map pattern key ",v443))
break
end
if (not R.call(v310,v437,",")) then
R.call(v312,v437,"}")
break
end
end
end
do return R.list("pmap",v438,v439,v440) end

end
return R.None
end end
error("no matching clause for parse_map_pattern") end)
v295["parse_map_pattern"] = v327
v328 = R.fn("parse_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v446 = R.patternArg(A,K,0,"ps")

do
if v358 then
do return R.list("pwild") end
end
local v447 = R.call(v304,v446)
local v448 = R.get(v447,R.num("0"))
local v449 = R.get(v447,R.num("1"))
if R.bin("==",v449,"{") then
R.call(v309,v446)
do return R.call(v327,v446,"") end
end
if ((R.bin("==",v448,"name") and R.bin("==",R.call(v307,v446),"%")) and R.bin("==",R.get(R.call(v308,v446,R.num("2")),R.num("1")),"{")) then
R.call(v309,v446)
R.call(v309,v446)
R.call(v309,v446)
do return R.call(v327,v446,v449) end
end
if R.bin("==",v449,"_") then
R.call(v309,v446)
do return R.list("pwild") end
end
if R.bin("==",v448,"num") then
R.call(v309,v446)
do return R.list("plit",R.list("num",v449)) end
end
if R.bin("==",v449,"^") then
R.call(v309,v446)
local v450 = R.call(v305,v446)
R.call(v309,v446)
do return R.list("plit",R.list("var",v450)) end
end
if R.bin("==",v449,"$") then
R.call(v309,v446)
local v451 = R.call(v305,v446)
R.call(v309,v446)
do return R.list("plit",R.list("var",v451)) end
end
if ((R.bin("==",v448,"name") and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v449,R.num("1"),R.num("1")),"$")) and R.bin(">",R.call(P["len"],v449),R.num("1"))) then
R.call(v309,v446)
do return R.list("plit",R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v449,R.num("2"),R.call(P["len"],v449)))) end
end
if R.bin("==",v448,"str") then
R.call(v309,v446)
if ((R.bin("==",R.call(v305,v446),"<>") or R.bin("==",R.call(v305,v446),"+")) or R.bin("==",R.call(v305,v446),"..")) then
R.call(v309,v446)
do return R.list("pprefix",R.list("str",v449),R.call(v328,v446)) end
end
do return R.list("plit",R.list("str",v449)) end
end
if R.bin("==",v448,"atom") then
R.call(v309,v446)
local v452 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v449,R.num("2"),R.call(P["len"],v449))
do return R.list("plit",R.list("atom",v452)) end
end
if (R.bin("==",v449,"true") or R.bin("==",v449,"false")) then
R.call(v309,v446)
do return R.list("plit",R.list("bool",v449)) end
end
if R.bin("==",v449,"None") then
R.call(v309,v446)
do return R.list("plit",R.list("none")) end
end
if R.bin("==",v449,"[") then
R.call(v309,v446)
local v453 = R.list()
local v454 = R.list()
if (not R.call(v310,v446,"]")) then
while true do
if v358 then
break
end
R.call(P["push_back"],v453,R.call(v328,v446))
if R.call(v310,v446,"|") then
v454 = R.assign(v454,R.list(R.call(v328,v446)))
R.call(v312,v446,"]")
break
end
if (not R.call(v310,v446,",")) then
R.call(v312,v446,"]")
break
end
end
end
do return R.list("plist",v453,v454) end
end
if R.bin("==",v449,"(") then
R.call(v309,v446)
local v455 = R.list()
if (not R.call(v310,v446,")")) then
while true do
if v358 then
break
end
R.call(P["push_back"],v455,R.call(v328,v446))
if (not R.call(v310,v446,",")) then
R.call(v312,v446,")")
break
end
end
end
do return R.list("ptuple",v455) end
end
if R.bin("==",v448,"name") then
R.call(v309,v446)
if R.bin("==",R.call(v305,v446),"(") then
R.call(v309,v446)
local v456 = R.list()
if (not R.call(v310,v446,")")) then
while true do
if v358 then
break
end
R.call(P["push_back"],v456,R.call(v328,v446))
if (not R.call(v310,v446,",")) then
R.call(v312,v446,")")
break
end
end
end
do return R.list("ptag",v449,v456) end
end
do return R.list("pvar",v449) end
end
R.call(v302,R.bin("+","bad pattern token ",v449))
do return R.list("pwild") end

end
return R.None
end end
error("no matching clause for parse_pattern") end)
v295["parse_pattern"] = v328
v329 = R.fn("read_annotation",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","mode"},false,false) then
local v457 = R.patternArg(A,K,0,"ps")
local v458 = R.patternArg(A,K,1,"mode")

do
if v358 then
do return R.list() end
end
local v459 = R.list()
local v460 = R.num("0")
while true do
if v358 then
break
end
local v461 = R.call(v304,v457)
local v462 = R.get(v461,R.num("0"))
local v463 = R.get(v461,R.num("1"))
if (((R.bin("==",v462,"eof") or R.bin("==",v462,"nl")) or R.bin("==",v462,"indent")) or R.bin("==",v462,"dedent")) then
break
end
if R.bin("==",v460,R.num("0")) then
if (R.bin("==",v458,"param") and ((R.bin("==",v463,",") or R.bin("==",v463,")")) or R.bin("==",v463,"\\\\"))) then
break
end
if (R.bin("==",v458,"closure_param") and ((R.bin("==",v463,",") or R.bin("==",v463,"|")) or R.bin("==",v463,")"))) then
break
end
if (R.bin("==",v458,"return") and (R.bin("==",v463,"=") or R.bin("==",v463,"when"))) then
break
end
if (R.bin("==",v458,"decl") and (R.bin("==",v463,"=") or R.bin("==",v463,":="))) then
break
end
end
if ((R.bin("==",v463,"(") or R.bin("==",v463,"[")) or R.bin("==",v463,"{")) then
v460 = R.assign(v460,R.bin("+",v460,R.num("1")))
elseif ((R.bin("==",v463,")") or R.bin("==",v463,"]")) or R.bin("==",v463,"}")) then
v460 = R.assign(v460,R.bin("-",v460,R.num("1")))
end
R.call(P["push_back"],v459,v463)
R.call(v309,v457)
end
do return v459 end

end
return R.None
end end
error("no matching clause for read_annotation") end)
v295["read_annotation"] = v329
v330 = R.fn("parse_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","closing"},false,false) then
local v464 = R.patternArg(A,K,0,"ps")
local v465 = R.patternArg(A,K,1,"closing")

do
R.call(v312,v464,"(")
local v466 = R.list()
local v467 = R.list()
local v468 = R.list()
local v469 = R.list()
local v470 = R.num("0")
if (not R.call(v310,v464,")")) then
while true do
if v358 then
break
end
if (R.bin("==",R.call(v305,v464),"*") or R.bin("==",R.call(v305,v464),"**")) then
local v471 = R.call(v305,v464)
R.call(v309,v464)
local v472 = R.call(v328,v464)
if R.call(v310,v464,":") then
v472 = R.assign(v472,R.list("pann",v472,R.call(v329,v464,"param")))
end
if R.bin("==",v471,"**") then
v469 = R.assign(v469,v472)
else
v468 = R.assign(v468,v472)
end
else
R.call(P["push_back"],v466,R.call(v328,v464))
R.call(P["push_back"],v467,R.list())
if R.call(v310,v464,":") then
local v473 = R.call(v329,v464,"param")
local v474 = v470
while R.bin("<",v474,R.call(P["len"],v466)) do
R.set(v466,v474,R.list("pann",R.get(v466,v474),v473))
v474 = R.assign(v474,R.bin("+",v474,R.num("1")))
end
v470 = R.assign(v470,R.call(P["len"],v466))
end
if R.call(v310,v464,"\\\\") then
R.set(v467,R.bin("-",R.call(P["len"],v467),R.num("1")),R.list(R.call(v344,v464)))
end
end
if (not R.call(v310,v464,",")) then
R.call(v312,v464,v465)
break
end
end
end
do return R.list(v466,v467,v468,v469) end

end
return R.None
end end
error("no matching clause for parse_params") end)
v295["parse_params"] = v330
v331 = R.fn("parse_closure_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v475 = R.patternArg(A,K,0,"ps")

do
local v476 = R.list()
local v477 = R.list()
local v478 = R.list()
if R.bin("==",R.call(v305,v475),"|") then
R.call(v309,v475)
do return R.list(v476,v477,v478) end
end
while true do
if v358 then
break
end
if (R.bin("==",R.call(v305,v475),"*") or R.bin("==",R.call(v305,v475),"**")) then
local v479 = R.call(v305,v475)
R.call(v309,v475)
local v480 = R.call(v328,v475)
if R.bin("==",v479,"**") then
v478 = R.assign(v478,v480)
else
v477 = R.assign(v477,v480)
end
else
local v481 = R.call(v328,v475)
if R.call(v310,v475,":") then
v481 = R.assign(v481,R.list("pann",v481,R.call(v329,v475,"closure_param")))
end
R.call(P["push_back"],v476,v481)
end
if (not R.call(v310,v475,",")) then
R.call(v312,v475,"|")
break
end
end
do return R.list(v476,v477,v478) end

end
return R.None
end end
error("no matching clause for parse_closure_params") end)
v295["parse_closure_params"] = v331
v332 = R.fn("parse_clause_generics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v482 = R.patternArg(A,K,0,"ps")

do
local v483 = R.list()
while R.bin("==",R.call(v305,v482),"'") do
R.call(v309,v482)
local v484 = R.call(v305,v482)
R.call(v309,v482)
R.call(P["push_back"],v483,R.bin("+","'",v484))
end
do return v483 end

end
return R.None
end end
error("no matching clause for parse_clause_generics") end)
v295["parse_clause_generics"] = v332
v333 = R.fn("parse_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","decorators","doc"},false,false) then
local v485 = R.patternArg(A,K,0,"ps")
local v486 = R.patternArg(A,K,1,"decorators")
local v487 = R.patternArg(A,K,2,"doc")

do
local v488 = R.call(v305,v485)
R.call(v309,v485)
local v489 = R.call(v305,v485)
R.call(v309,v485)
local v490 = R.list()
while true do
if v358 then
break
end
local v491 = R.call(v332,v485)
if R.bin("!=",R.call(v305,v485),"(") then
R.call(v302,"expected function parameters")
break
end
local v492 = R.call(v330,v485,")")
local v493 = R.get(v492,R.num("0"))
local v494 = R.get(v492,R.num("1"))
local v495 = R.get(v492,R.num("2"))
local v496 = R.get(v492,R.num("3"))
local v497 = R.list()
if R.call(v310,v485,":") then
v497 = R.assign(v497,R.call(v329,v485,"return"))
end
local v498 = R.list()
if R.call(v310,v485,"when") then
v498 = R.assign(v498,R.list(R.call(v344,v485)))
end
R.call(v312,v485,"=")
local v499 = R.call(v322,v485)
R.call(P["push_back"],v490,R.list(v493,v494,v498,v499,v497,v491,v495,v496))
if (((R.bin("==",R.call(v305,v485),"fun") or R.bin("==",R.call(v305,v485),"op")) and R.bin("==",R.call(v305,v485),v488)) and R.bin("==",R.call(v307,v485),v489)) then
R.call(v309,v485)
R.call(v309,v485)
else
break
end
end
do return R.list(v488,v489,v490,v486,v487) end

end
return R.None
end end
error("no matching clause for parse_function") end)
v295["parse_function"] = v333
v334 = R.fn("parse_typedef",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v500 = R.patternArg(A,K,0,"ps")

do
if v358 then
do return R.list("error") end
end
R.call(v309,v500)
local v501 = R.call(v305,v500)
R.call(v309,v500)
local v502 = R.list()
while R.bin("==",R.call(v305,v500),"'") do
R.call(v309,v500)
R.call(P["push_back"],v502,R.bin("+","'",R.call(v305,v500)))
R.call(v309,v500)
end
R.call(v312,v500,"=")
local v503 = R.call(v329,v500,"typedef")
R.call(v314,v500)
do return R.list("typedef",v501,v502,v503) end

end
return R.None
end end
error("no matching clause for parse_typedef") end)
v295["parse_typedef"] = v334
v335 = R.fn("parse_use",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v504 = R.patternArg(A,K,0,"ps")

do
if v358 then
do return R.list("error") end
end
R.call(v309,v504)
local v505 = R.list(R.list("name",R.call(v305,v504)))
R.call(v309,v504)
while true do
if v358 then
break
end
if R.bin("==",R.call(v305,v504),"...") then
R.call(v309,v504)
R.call(P["push_back"],v505,R.list("all"))
break
end
if (not R.call(v310,v504,".")) then
break
end
if R.bin("==",R.call(v305,v504),"...") then
R.call(v309,v504)
R.call(P["push_back"],v505,R.list("all"))
break
end
if R.call(v310,v504,"{") then
local v506 = R.list()
if (not R.call(v310,v504,"}")) then
while true do
if v358 then
break
end
R.call(P["push_back"],v506,R.call(v305,v504))
R.call(v309,v504)
if (not R.call(v310,v504,",")) then
R.call(v312,v504,"}")
break
end
end
end
R.call(P["push_back"],v505,R.list("group",v506))
break
end
R.call(P["push_back"],v505,R.list("name",R.call(v305,v504)))
R.call(v309,v504)
end
R.call(v314,v504)
do return R.list("use",v505) end

end
return R.None
end end
error("no matching clause for parse_use") end)
v295["parse_use"] = v335
v336 = R.fn("parse_mod",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v507 = R.patternArg(A,K,0,"ps")

do
if v358 then
do return R.list("error") end
end
R.call(v309,v507)
local v508 = R.call(v305,v507)
R.call(v309,v507)
R.call(v312,v507,":")
local v509 = R.call(v322,v507)
do return R.list("mod",v508,v509) end

end
return R.None
end end
error("no matching clause for parse_mod") end)
v295["parse_mod"] = v336
v337 = R.fn("label_active",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","name"},false,false) then
local v510 = R.patternArg(A,K,0,"ps")
local v511 = R.patternArg(A,K,1,"name")

do
if R.bin("<",R.call(P["len"],v510),R.num("4")) then
do return false end
end
for v512 in R.iter(R.get(v510,R.num("3"))) do
if true then
local v513 = v512

if R.bin("==",v513,v511) then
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
local v514 = R.patternArg(A,K,0,"ps")
local v515 = R.patternArg(A,K,1,"want")

do
local v516 = R.get(v514,R.num("0"))
local v517 = R.get(v514,R.num("1"))
local v518 = R.num("0")
while R.bin("<",v517,R.call(P["len"],v516)) do
local v519 = R.get(v516,v517)
local v520 = R.get(v519,R.num("0"))
local v521 = R.get(v519,R.num("1"))
if (((R.bin("==",v520,"nl") or R.bin("==",v520,"eof")) or R.bin("==",v520,"indent")) or R.bin("==",v520,"dedent")) then
do return false end
end
if (R.bin("==",v518,R.num("0")) and R.bin("==",v521,v515)) then
do return true end
end
if ((R.bin("==",v521,"(") or R.bin("==",v521,"[")) or R.bin("==",v521,"{")) then
v518 = R.assign(v518,R.bin("+",v518,R.num("1")))
elseif ((R.bin("==",v521,")") or R.bin("==",v521,"]")) or R.bin("==",v521,"}")) then
v518 = R.assign(v518,R.bin("-",v518,R.num("1")))
end
v517 = R.assign(v517,R.bin("+",v517,R.num("1")))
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
local v522 = R.patternArg(A,K,0,"ps")

do
local v523 = R.list()
if v358 then
do return v523 end
end
if R.call(v310,v522,")") then
do return v523 end
end
while true do
if v358 then
break
end
if R.call(v310,v522,"*") then
R.call(P["push_back"],v523,R.list("spread",R.call(v344,v522)))
elseif R.call(v310,v522,"**") then
R.call(P["push_back"],v523,R.list("kwspread",R.call(v344,v522)))
elseif (R.bin("==",R.call(v306,v522),"name") and R.bin("==",R.call(v307,v522),"=")) then
local v524 = R.call(v305,v522)
R.call(v309,v522)
R.call(v309,v522)
R.call(P["push_back"],v523,R.list("named",v524,R.call(v344,v522)))
else
R.call(P["push_back"],v523,R.call(v344,v522))
end
if R.call(v310,v522,",") then
if R.call(v310,v522,")") then
break
end
else
R.call(v312,v522,")")
break
end
end
do return v523 end

end
return R.None
end end
error("no matching clause for parse_arg_list") end)
v295["parse_arg_list"] = v339
v340 = R.fn("parse_decorator_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v525 = R.patternArg(A,K,0,"ps")

do
local v526 = R.call(v304,v525)
R.call(v309,v525)
local v527 = R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.get(v526,R.num("1")),R.num("2"),R.call(P["len"],R.get(v526,R.num("1")))))
if R.bin("==",R.call(v305,v525),"(") then
R.call(v309,v525)
v527 = R.assign(v527,R.list("call",v527,R.call(v339,v525)))
end
do return v527 end

end
return R.None
end end
error("no matching clause for parse_decorator_expr") end)
v295["parse_decorator_expr"] = v340
v341 = R.fn("scan_send",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v528 = R.patternArg(A,K,0,"ps")

do
local v529 = R.get(v528,R.num("0"))
local v530 = R.get(v528,R.num("1"))
local v531 = R.num("0")
local v532 = true
while R.bin("<",v530,R.call(P["len"],v529)) do
local v533 = R.get(v529,v530)
local v534 = R.get(v533,R.num("0"))
local v535 = R.get(v533,R.num("1"))
if (((R.bin("==",v534,"nl") or R.bin("==",v534,"eof")) or R.bin("==",v534,"indent")) or R.bin("==",v534,"dedent")) then
do return false end
end
if R.bin("==",v531,R.num("0")) then
if (R.bin("==",v535,":=") or R.bin("==",v535,"=")) then
do return false end
end
if R.bin("==",v535,"<-") then
if v532 then
do return false end
end
local v536 = R.get(R.get(v529,R.bin("-",v530,R.num("1"))),R.num("1"))
if ((R.bin("!=",R.call(v319,v536),R.num("0")) or R.bin("==",v536,"not")) or R.bin("==",v536,"!")) then
do local unused = R["None"] end
else
do return true end
end
end
end
if ((R.bin("==",v535,"(") or R.bin("==",v535,"[")) or R.bin("==",v535,"{")) then
v531 = R.assign(v531,R.bin("+",v531,R.num("1")))
elseif ((R.bin("==",v535,")") or R.bin("==",v535,"]")) or R.bin("==",v535,"}")) then
v531 = R.assign(v531,R.bin("-",v531,R.num("1")))
end
v532 = R.assign(v532,false)
v530 = R.assign(v530,R.bin("+",v530,R.num("1")))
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
local v537 = R.patternArg(A,K,0,"ps")

do
if v358 then
do return R.list("error") end
end
R.call(v309,v537)
R.call(v312,v537,":")
R.call(v313,v537,"nl")
R.call(v313,v537,"indent")
local v538 = R.list()
while (((not v358) and R.bin("!=",R.call(v306,v537),"dedent")) and R.bin("!=",R.call(v306,v537),"eof")) do
if R.bin("==",R.call(v306,v537),"nl") then
R.call(v309,v537)
elseif R.bin("==",R.call(v305,v537),"default") then
R.call(v309,v537)
R.call(v312,v537,":")
local v539 = R.call(v322,v537)
R.call(P["push_back"],v538,R.list("default",v539))
else
R.call(v312,v537,"case")
if (R.bin("==",R.call(v306,v537),"name") and R.bin("==",R.call(v307,v537),":=")) then
local v540 = R.call(v305,v537)
R.call(v309,v537)
R.call(v309,v537)
local v541 = R.call(v344,v537)
R.call(v312,v537,":")
local v542 = R.call(v322,v537)
R.call(P["push_back"],v538,R.list("recv",v540,R.get(v541,R.num("1")),v542))
else
local v543 = R.call(v344,v537)
if R.bin("==",R.call(v305,v537),"<-") then
R.call(v309,v537)
local v544 = R.call(v344,v537)
R.call(v312,v537,":")
local v545 = R.call(v322,v537)
R.call(P["push_back"],v538,R.list("send",v543,v544,v545))
else
R.call(v312,v537,":")
local v546 = R.call(v322,v537)
if R.bin("==",R.get(v543,R.num("0")),"receive") then
R.call(P["push_back"],v538,R.list("recv","",R.get(v543,R.num("1")),v546))
else
R.call(v302,"invalid select case")
end
end
end
end
end
R.call(v313,v537,"dedent")
do return R.list("select",v538) end

end
return R.None
end end
error("no matching clause for parse_select") end)
v295["parse_select"] = v342
v343 = R.fn("parse_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v547 = R.patternArg(A,K,0,"ps")

do
if v358 then
do return R.list("error") end
end
local v548 = R.call(v304,v547)
local v549 = R.get(v548,R.num("1"))
local v550 = R.call(v316,v547)
local v551 = R.list()
if ((R.bin("==",R.get(v548,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v549),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v549,R.num("1"),R.num("1")),"@")) then
while ((R.bin("==",R.call(v306,v547),"atom") and R.bin(">",R.call(P["len"],R.call(v305,v547)),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.call(v305,v547),R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v551,R.call(v340,v547))
if R.call(v310,v547,";") then
do local unused = R["None"] end
end
while R.bin("==",R.call(v306,v547),"nl") do
R.call(v309,v547)
end
end
if (R.bin("==",R.call(v305,v547),"fun") or R.bin("==",R.call(v305,v547),"op")) then
do return R.call(v333,v547,v551,v550) end
end
if (R.bin("==",R.call(v306,v547),"name") and R.bin("==",R.call(v307,v547),":=")) then
local v552 = R.call(v305,v547)
R.call(v309,v547)
R.call(v309,v547)
local v553 = R.call(v344,v547)
R.call(v314,v547)
do return R.list("decl",v552,R.list("decorate",v551,v553)) end
end
R.call(v302,"expected function or declaration after decorator")
end
if R.bin("==",v549,"use") then
do return R.call(v335,v547) end
end
if R.bin("==",v549,"typedef") then
do return R.call(v334,v547) end
end
if R.bin("==",v549,"select") then
do return R.call(v342,v547) end
end
if R.bin("==",v549,"mod") then
do return R.call(v336,v547) end
end
if (R.bin("==",v549,"fun") or R.bin("==",v549,"op")) then
do return R.call(v333,v547,v551,v550) end
end
if R.bin("==",v549,"yield") then
R.call(v309,v547)
if R.bin("==",R.call(v306,v547),"nl") then
R.call(v313,v547,"nl")
do return R.list("yield",R.list("none")) end
end
local v554 = R.call(v344,v547)
R.call(v314,v547)
do return R.list("yield",v554) end
end
if R.bin("==",v549,"go") then
R.call(v309,v547)
local v555 = R.call(v344,v547)
R.call(v314,v547)
do return R.list("go",v555) end
end
if (((R.bin("==",R.get(v548,R.num("0")),"name") or R.bin("==",v549,"block")) and R.bin("==",R.call(v307,v547),":")) and R.bin("==",R.get(R.call(v308,v547,R.num("2")),R.num("0")),"nl")) then
local v556 = v549
R.call(v309,v547)
R.call(v309,v547)
if R.bin("<",R.call(P["len"],v547),R.num("4")) then
R.call(P["push_back"],v547,R.list())
end
R.call(P["push_back"],R.get(v547,R.num("3")),v556)
local v557 = R.call(v322,v547)
R.call(P["remove"],R.get(v547,R.num("3")),R.bin("-",R.call(P["len"],R.get(v547,R.num("3"))),R.num("1")))
do return R.list("labeled",v556,v557) end
end
if R.bin("==",v549,"if") then
do return R.call(v323,v547) end
end
if R.bin("==",v549,"while") then
do return R.call(v324,v547) end
end
if (R.bin("==",v549,"for") or R.bin("==",v549,"efor")) then
do return R.call(v326,v547,v549) end
end
if R.bin("==",v549,"return") then
R.call(v309,v547)
if R.bin("==",R.call(v306,v547),"nl") then
R.call(v313,v547,"nl")
do return R.list("return",R.list("none")) end
end
local v558 = R.call(v344,v547)
R.call(v314,v547)
do return R.list("return",v558) end
end
if R.bin("==",v549,"break") then
R.call(v309,v547)
if R.bin("==",R.call(v306,v547),"nl") then
R.call(v313,v547,"nl")
do return R.list("break") end
end
local v559 = R.call(v304,v547)
if ((R.bin("==",R.get(v559,R.num("0")),"name") and R.bin("==",R.get(R.call(v308,v547,R.num("1")),R.num("0")),"nl")) and R.call(v337,v547,R.get(v559,R.num("1")))) then
R.call(v309,v547)
R.call(v314,v547)
do return R.list("break_label",R.get(v559,R.num("1"))) end
end
local v560 = R.call(v344,v547)
R.call(v314,v547)
do return R.list("break_value",v560) end
end
if (R.bin("==",R.get(v548,R.num("0")),"name") and R.bin("==",R.call(v307,v547),":=")) then
R.call(v309,v547)
R.call(v309,v547)
local v561 = R.call(v344,v547)
R.call(v314,v547)
do return R.list("decl",v549,v561) end
end
if R.call(v341,v547) then
local v562 = R.call(v344,v547)
R.call(v312,v547,"<-")
local v563 = R.call(v344,v547)
R.call(v314,v547)
do return R.list("send",v562,v563) end
end
if (R.bin("==",R.get(v548,R.num("0")),"name") and R.bin("==",R.call(v307,v547),":")) then
R.call(v309,v547)
R.call(v309,v547)
local v564 = R.call(v329,v547,"decl")
if R.bin("==",R.call(P["len"],v564),R.num("0")) then
R.call(v302,"empty type annotation")
end
if ((not R.call(v310,v547,"=")) and (not R.call(v310,v547,":="))) then
R.call(v302,"expected = after type annotation")
end
local v565 = R.call(v344,v547)
if ((R.bin(">",R.call(P["len"],v564),R.num("0")) and R.bin("==",R.get(v565,R.num("0")),"maplit")) and R.bin("==",R.get(v565,R.num("1")),"")) then
R.set(v565,R.num("1"),R.get(v564,R.num("0")))
end
R.call(v314,v547)
do return R.list("decl_typed",v549,v564,v565) end
end
if R.call(v338,v547,":=") then
local v566 = R.call(v325,v547)
R.call(v312,v547,":=")
local v567 = R.call(v344,v547)
R.call(v314,v547)
do return R.list("destructure",v566,v567) end
end
local v568 = R.call(v344,v547)
if R.bin("==",R.call(v305,v547),"=") then
R.call(v309,v547)
local v569 = R.call(v344,v547)
R.call(v314,v547)
do return R.list("assign",v568,v569) end
end
R.call(v314,v547)
do return R.list("expr",v568) end

end
return R.None
end end
error("no matching clause for parse_statement") end)
v295["parse_statement"] = v343
v344 = R.fn("parse_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v570 = R.patternArg(A,K,0,"ps")

do
if v358 then
do return R.list("none") end
end
do return R.call(v345,v570,R.num("1")) end

end
return R.None
end end
error("no matching clause for parse_expr") end)
v295["parse_expr"] = v344
v345 = R.fn("parse_binary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","minp"},false,false) then
local v571 = R.patternArg(A,K,0,"ps")
local v572 = R.patternArg(A,K,1,"minp")

do
local v573 = R.call(v346,v571)
while true do
if v358 then
break
end
local v574 = R.call(v305,v571)
local v575 = R.call(v319,v574)
if (R.bin("==",v575,R.num("0")) or R.bin("<",v575,v572)) then
break
end
R.call(v309,v571)
local v576 = R.call(v345,v571,R.bin("+",v575,R.num("1")))
v573 = R.assign(v573,R.list("binary",v574,v573,v576))
end
do return v573 end

end
return R.None
end end
error("no matching clause for parse_binary") end)
v295["parse_binary"] = v345
v346 = R.fn("parse_unary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v577 = R.patternArg(A,K,0,"ps")

do
local v578 = R.call(v305,v577)
if ((R.bin("==",v578,"-") or R.bin("==",v578,"not")) or R.bin("==",v578,"!")) then
R.call(v309,v577)
do return R.list("unary",v578,R.call(v346,v577)) end
end
if R.bin("==",v578,"<-") then
R.call(v309,v577)
do return R.list("receive",R.call(v347,v577)) end
end
do return R.call(v347,v577) end

end
return R.None
end end
error("no matching clause for parse_unary") end)
v295["parse_unary"] = v346
v347 = R.fn("parse_postfix",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v579 = R.patternArg(A,K,0,"ps")

do
local v580 = R.call(v354,v579)
while true do
if v358 then
break
end
if R.bin("==",R.call(v305,v579),"(") then
R.call(v309,v579)
local v581 = R.call(v339,v579)
v580 = R.assign(v580,R.list("call",v580,v581))
elseif R.bin("==",R.call(v305,v579),".") then
R.call(v309,v579)
local v582 = R.call(v305,v579)
R.call(v309,v579)
v580 = R.assign(v580,R.list("field",v580,v582))
elseif R.bin("==",R.call(v305,v579),"[") then
R.call(v309,v579)
local v583 = R.call(v344,v579)
R.call(v312,v579,"]")
v580 = R.assign(v580,R.list("index",v580,v583))
elseif R.bin("==",R.call(v305,v579),"?") then
R.call(v309,v579)
v580 = R.assign(v580,R.list("propagate",v580))
else
break
end
end
do return v580 end

end
return R.None
end end
error("no matching clause for parse_postfix") end)
v295["parse_postfix"] = v347
v348 = R.fn("parse_map_entries",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","map_keys","vals"},false,false) then
local v584 = R.patternArg(A,K,0,"ps")
local v585 = R.patternArg(A,K,1,"map_keys")
local v586 = R.patternArg(A,K,2,"vals")

do
while ((not v358) and (not R.call(v310,v584,"}"))) do
local v587 = R.call(v304,v584)
local v588 = R.get(v587,R.num("0"))
local v589 = R.get(v587,R.num("1"))
if R.bin("==",v588,"atom") then
R.call(v309,v584)
local v590 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v589,R.num("2"),R.call(P["len"],v589))
R.call(P["push_back"],v585,R.list("atom",v590))
if R.call(v310,v584,":") then
R.call(P["push_back"],v586,R.call(v344,v584))
else
R.call(P["push_back"],v586,R.list("var",v590))
end
elseif R.bin("==",v588,"str") then
R.call(v309,v584)
R.call(P["push_back"],v585,R.list("str",v589))
R.call(v312,v584,":")
R.call(P["push_back"],v586,R.call(v344,v584))
elseif R.bin("==",v589,"[") then
R.call(v309,v584)
local v591 = R.call(v344,v584)
R.call(v312,v584,"]")
R.call(v312,v584,":")
R.call(P["push_back"],v585,v591)
R.call(P["push_back"],v586,R.call(v344,v584))
elseif R.bin("==",v588,"name") then
R.call(v309,v584)
R.call(P["push_back"],v585,R.list("atom",v589))
R.call(v312,v584,":")
R.call(P["push_back"],v586,R.call(v344,v584))
else
R.call(v302,R.bin("+","bad map key ",v589))
break
end
if (not R.call(v310,v584,",")) then
R.call(v312,v584,"}")
break
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_map_entries") end)
v295["parse_map_entries"] = v348
v349 = R.fn("parse_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v592 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v306,v592),"nl") then
do return R.list(R.call(v322,v592),true) end
end
local v593 = R.call(v344,v592)
do return R.list(R.list(R.list("expr",v593)),false) end

end
return R.None
end end
error("no matching clause for parse_branch_body") end)
v295["parse_branch_body"] = v349
v350 = R.fn("parse_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v594 = R.patternArg(A,K,0,"ps")

do
R.call(v309,v594)
local v595 = R.list()
local v596 = R.call(v344,v594)
R.call(v312,v594,":")
local v597 = R.call(v349,v594)
R.call(P["push_back"],v595,R.list(v596,R.get(v597,R.num("0"))))
local v598 = R.get(v597,R.num("1"))
while R.bin("==",R.call(v305,v594),"elif") do
R.call(v309,v594)
local v599 = R.call(v344,v594)
R.call(v312,v594,":")
local v600 = R.call(v349,v594)
R.call(P["push_back"],v595,R.list(v599,R.get(v600,R.num("0"))))
v598 = R.assign(v598,R.get(v600,R.num("1")))
end
local v601 = R.list()
if R.bin("==",R.call(v305,v594),"else") then
R.call(v309,v594)
R.call(v312,v594,":")
local v602 = R.call(v349,v594)
v601 = R.assign(v601,R.get(v602,R.num("0")))
v598 = R.assign(v598,R.get(v602,R.num("1")))
end
if v598 then
R.set(v594,R.num("2"),true)
end
do return R.list("ifexpr",v595,v601) end

end
return R.None
end end
error("no matching clause for parse_if_expr") end)
v295["parse_if_expr"] = v350
v351 = R.fn("parse_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v603 = R.patternArg(A,K,0,"ps")

do
R.call(v309,v603)
local v604 = R.list(R.call(v344,v603))
while R.call(v310,v603,",") do
R.call(P["push_back"],v604,R.call(v344,v603))
end
R.call(v312,v603,":")
R.call(v313,v603,"nl")
R.call(v313,v603,"indent")
local v605 = R.list()
while (((not v358) and R.bin("!=",R.call(v306,v603),"dedent")) and R.bin("!=",R.call(v306,v603),"eof")) do
if R.bin("==",R.call(v306,v603),"nl") then
R.call(v309,v603)
else
local v606 = R.call(v325,v603)
local v607 = R.list()
if R.call(v310,v603,"when") then
v607 = R.assign(v607,R.list(R.call(v344,v603)))
end
R.call(v312,v603,"=>")
local v608 = R.list()
if R.bin("==",R.call(v306,v603),"nl") then
v608 = R.assign(v608,R.call(v322,v603))
elseif (R.bin("==",R.call(v305,v603),"_") and R.bin("==",R.call(v307,v603),"")) then
R.call(v309,v603)
R.call(v313,v603,"nl")
else
local v609 = R.call(v344,v603)
v608 = R.assign(v608,R.list(R.list("expr",v609)))
R.call(v314,v603)
end
R.call(P["push_back"],v605,R.list(v606,v607,v608))
end
end
R.call(v313,v603,"dedent")
R.set(v603,R.num("2"),true)
do return R.list("matchexpr",v604,v605) end

end
return R.None
end end
error("no matching clause for parse_match_expr") end)
v295["parse_match_expr"] = v351
v352 = R.fn("parse_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v610 = R.patternArg(A,K,0,"ps")
local v611 = R.patternArg(A,K,1,"kind")

do
R.call(v309,v610)
if R.bin("==",v611,"while") then
local v612 = R.call(v344,v610)
R.call(v312,v610,":")
local v613 = R.call(v322,v610)
R.set(v610,R.num("2"),true)
do return R.list("loopexpr","while",v612,R.list(),R.list(),v613) end
end
if (R.bin("==",v611,"for") or R.bin("==",v611,"efor")) then
local v614 = R.call(v325,v610)
R.call(v312,v610,"in")
local v615 = R.call(v344,v610)
R.call(v312,v610,":")
local v616 = R.call(v322,v610)
R.set(v610,R.num("2"),true)
do return R.list("loopexpr",v611,R.list("none"),v614,v615,v616) end
end
R.call(v312,v610,":")
local v617 = R.call(v322,v610)
R.set(v610,R.num("2"),true)
do return R.list("loopexpr","loop",R.list("none"),R.list(),R.list(),v617) end

end
return R.None
end end
error("no matching clause for parse_loop_expr") end)
v295["parse_loop_expr"] = v352
v353 = R.fn("parse_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v618 = R.patternArg(A,K,0,"ps")

do
local v619 = R.list()
if v358 then
do return v619 end
end
if R.call(v310,v618,"}") then
do return v619 end
end
while true do
if v358 then
break
end
local v620 = R.call(v304,v618)
local v621 = R.get(v620,R.num("1"))
local v622 = R.list()
while ((R.bin("==",R.get(v620,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v621),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v621,R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v622,R.call(v340,v618))
if R.call(v310,v618,";") then
do local unused = R["None"] end
end
v620 = R.assign(v620,R.call(v304,v618))
v621 = R.assign(v621,R.get(v620,R.num("1")))
end
if R.bin(">",R.call(P["len"],v622),R.num("0")) then
if (R.bin("==",R.get(v620,R.num("0")),"name") and R.bin("==",R.call(v307,v618),":=")) then
R.call(v309,v618)
R.call(v309,v618)
R.call(P["push_back"],v619,R.list("decl",v621,R.list("decorate",v622,R.call(v344,v618))))
else
R.call(v302,"expected decorated declaration in closure")
end
elseif R.bin("==",R.get(v620,R.num("0")),"doc") then
R.call(v309,v618)
elseif R.bin("==",v621,"return") then
R.call(v309,v618)
if (R.bin("==",R.call(v305,v618),"}") or R.bin("==",R.call(v305,v618),";")) then
R.call(P["push_back"],v619,R.list("return",R.list("none")))
else
R.call(P["push_back"],v619,R.list("return",R.call(v344,v618)))
end
elseif R.bin("==",v621,"break") then
R.call(v309,v618)
if (R.bin("==",R.call(v305,v618),"}") or R.bin("==",R.call(v305,v618),";")) then
R.call(P["push_back"],v619,R.list("break"))
else
R.call(P["push_back"],v619,R.list("break_value",R.call(v344,v618)))
end
elseif (R.bin("==",R.get(v620,R.num("0")),"name") and R.bin("==",R.call(v307,v618),":=")) then
R.call(v309,v618)
R.call(v309,v618)
R.call(P["push_back"],v619,R.list("decl",v621,R.call(v344,v618)))
elseif R.call(v341,v618) then
local v623 = R.call(v344,v618)
R.call(v312,v618,"<-")
local v624 = R.call(v344,v618)
R.call(P["push_back"],v619,R.list("send",v623,v624))
else
local v625 = R.call(v344,v618)
if R.bin("==",R.call(v305,v618),"=") then
R.call(v309,v618)
R.call(P["push_back"],v619,R.list("assign",v625,R.call(v344,v618)))
else
R.call(P["push_back"],v619,R.list("expr",v625))
end
end
if R.call(v310,v618,"}") then
break
end
R.call(v312,v618,";")
if R.call(v310,v618,"}") then
break
end
end
do return v619 end

end
return R.None
end end
error("no matching clause for parse_closure_body") end)
v295["parse_closure_body"] = v353
v354 = R.fn("parse_primary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v626 = R.patternArg(A,K,0,"ps")

do
if v358 then
do return R.list("none") end
end
local v627 = R.call(v304,v626)
local v628 = R.get(v627,R.num("0"))
local v629 = R.get(v627,R.num("1"))
if (((R.bin("==",v628,"nl") or R.bin("==",v628,"eof")) or R.bin("==",v628,"indent")) or R.bin("==",v628,"dedent")) then
R.call(v302,R.bin("+","unexpected token ",R.call(v311,v626)))
do return R.list("none") end
end
if R.bin("==",v629,"if") then
do return R.call(v350,v626) end
end
if R.bin("==",v629,"match") then
do return R.call(v351,v626) end
end
if (((R.bin("==",v629,"loop") or R.bin("==",v629,"while")) or R.bin("==",v629,"for")) or R.bin("==",v629,"efor")) then
do return R.call(v352,v626,v629) end
end
if R.bin("==",v629,"{") then
R.call(v309,v626)
local v630 = R.list()
local v631 = R.list()
R.call(v348,v626,v630,v631)
do return R.list("maplit","",v630,v631) end
end
if ((R.bin("==",v628,"name") and R.bin("==",R.call(v307,v626),"%")) and R.bin("==",R.get(R.call(v308,v626,R.num("2")),R.num("1")),"{")) then
R.call(v309,v626)
R.call(v309,v626)
R.call(v309,v626)
local v632 = R.list()
local v633 = R.list()
R.call(v348,v626,v632,v633)
do return R.list("maplit",v629,v632,v633) end
end
if R.bin("==",v629,"(") then
R.call(v309,v626)
if R.call(v310,v626,")") then
do return R.list("tuple",R.list()) end
end
local v634 = R.call(v344,v626)
if R.call(v310,v626,")") then
do return v634 end
end
R.call(v312,v626,",")
local v635 = R.list(v634)
while true do
if R.call(v310,v626,")") then
break
end
R.call(P["push_back"],v635,R.call(v344,v626))
if R.call(v310,v626,",") then
if R.call(v310,v626,")") then
break
end
else
R.call(v312,v626,")")
break
end
end
do return R.list("tuple",v635) end
end
if R.bin("==",v629,"[") then
R.call(v309,v626)
local v636 = R.list()
if (not R.call(v310,v626,"]")) then
while true do
R.call(P["push_back"],v636,R.call(v344,v626))
if R.call(v310,v626,",") then
if R.call(v310,v626,"]") then
break
end
else
R.call(v312,v626,"]")
break
end
end
end
do return R.list("list",v636) end
end
if (R.bin("==",v629,"|") or R.bin("==",v629,"||")) then
R.call(v309,v626)
local v637 = R.list()
local v638 = R.list()
local v639 = R.list()
if R.bin("==",v629,"|") then
local v640 = R.call(v331,v626)
v637 = R.assign(v637,R.get(v640,R.num("0")))
v638 = R.assign(v638,R.get(v640,R.num("1")))
v639 = R.assign(v639,R.get(v640,R.num("2")))
end
while R.bin("==",R.call(v306,v626),"nl") do
R.call(v309,v626)
end
R.call(v312,v626,"{")
local v641 = R.call(v353,v626)
do return R.list("closure",v637,v641,v638,v639) end
end
R.call(v309,v626)
if R.bin("==",v628,"num") then
do return R.list("num",v629) end
end
if R.bin("==",v628,"str") then
do return R.list("str",v629) end
end
if (R.bin("==",v629,"true") or R.bin("==",v629,"false")) then
do return R.list("bool",v629) end
end
if R.bin("==",v629,"None") then
do return R.list("none") end
end
if R.bin("==",v628,"atom") then
local v642 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v629,R.num("2"),R.call(P["len"],v629))
do return R.list("atom",v642) end
end
if R.bin("==",v628,"name") then
do return R.list("var",v629) end
end
R.call(v302,R.bin("+","unexpected token ",R.call(v311,v626)))
do return R.list("none") end

end
return R.None
end end
error("no matching clause for parse_primary") end)
v295["parse_primary"] = v354
end
local v643 = {__module=true}
do
local v644 = ""
local v645 = false
local v646
v646 = R.fn("set_lex_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v647 = R.patternArg(A,K,0,"name")

do
v644 = R.assign(v644,v647)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_lex_file") end)
v643["set_lex_file"] = v646
local v648
v648 = R.fn("is_letter",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v649 = R.patternArg(A,K,0,"c")

do
do return (((R.bin(">=",v649,R.num("65")) and R.bin("<=",v649,R.num("90"))) or (R.bin(">=",v649,R.num("97")) and R.bin("<=",v649,R.num("122")))) or R.bin("==",v649,R.num("95"))) end

end
return R.None
end end
error("no matching clause for is_letter") end)
v643["is_letter"] = v648
local v650
v650 = R.fn("is_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v651 = R.patternArg(A,K,0,"c")

do
do return (R.bin(">=",v651,R.num("48")) and R.bin("<=",v651,R.num("57"))) end

end
return R.None
end end
error("no matching clause for is_digit") end)
v643["is_digit"] = v650
local v652
v652 = R.fn("is_space",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v653 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v653,R.num("32")) or R.bin("==",v653,R.num("9"))) end

end
return R.None
end end
error("no matching clause for is_space") end)
v643["is_space"] = v652
local v654
v654 = R.fn("is_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v655 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v655,R.num("10")) or R.bin("==",v655,R.num("13"))) end

end
return R.None
end end
error("no matching clause for is_newline") end)
v643["is_newline"] = v654
local v656
v656 = R.fn("newline_len",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","i","n"},false,false) then
local v657 = R.patternArg(A,K,0,"src")
local v658 = R.patternArg(A,K,1,"i")
local v659 = R.patternArg(A,K,2,"n")

do
if (((R.bin("<=",v658,v659) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v657,v658),R.num("13"))) and R.bin("<=",R.bin("+",v658,R.num("1")),v659)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v657,R.bin("+",v658,R.num("1"))),R.num("10"))) then
do return R.num("2") end
end
do return R.num("1") end

end
return R.None
end end
error("no matching clause for newline_len") end)
v643["newline_len"] = v656
local v660
v660 = R.fn("lex_line_starts",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v661 = R.patternArg(A,K,0,"src")

do
local v662 = R.list(R.num("1"))
local v663 = R.num("1")
local v664 = R.call(P["len"],v661)
while R.bin("<=",v663,v664) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v661,v663),R.num("10")) then
R.call(P["push_back"],v662,R.bin("+",v663,R.num("1")))
end
v663 = R.assign(v663,R.bin("+",v663,R.num("1")))
end
do return v662 end

end
return R.None
end end
error("no matching clause for lex_line_starts") end)
v643["lex_line_starts"] = v660
local v665
v665 = R.fn("lex_line_col",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st","pos"},false,false) then
local v666 = R.patternArg(A,K,0,"st")
local v667 = R.patternArg(A,K,1,"pos")

do
local v668 = R.get(v666,R.num("7"))
local v669 = R.num("0")
local v670 = R.bin("-",R.call(P["len"],v668),R.num("1"))
while R.bin("<",v669,v670) do
local v671 = R.bin("/",R.bin("+",R.bin("+",v669,v670),R.num("1")),R.num("2"))
v671 = R.assign(v671,R.bin("-",v671,R.bin("%",v671,R.num("1"))))
if R.bin("<=",R.get(v668,v671),v667) then
v669 = R.assign(v669,v671)
else
v670 = R.assign(v670,R.bin("-",v671,R.num("1")))
end
end
do return R.list(R.bin("+",v669,R.num("1")),R.bin("+",R.bin("-",v667,R.get(v668,v669)),R.num("1"))) end

end
return R.None
end end
error("no matching clause for lex_line_col") end)
v643["lex_line_col"] = v665
local v672
v672 = R.fn("push_token",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st","kind","text","pos"},false,false) then
local v673 = R.patternArg(A,K,0,"st")
local v674 = R.patternArg(A,K,1,"kind")
local v675 = R.patternArg(A,K,2,"text")
local v676 = R.patternArg(A,K,3,"pos")

do
local v677 = R.call(v665,v673,v676)
R.call(P["push_back"],R.get(v673,R.num("5")),R.list(v674,v675,R.get(v677,R.num("0")),R.get(v677,R.num("1"))))
do return R["None"] end

end
return R.None
end end
error("no matching clause for push_token") end)
v643["push_token"] = v672
local v678
v678 = R.fn("lex_fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","pos","msg"},false,false) then
local v679 = R.patternArg(A,K,0,"src")
local v680 = R.patternArg(A,K,1,"pos")
local v681 = R.patternArg(A,K,2,"msg")

do
local v682 = R.num("1")
local v683 = R.num("1")
local v684 = R.num("1")
while (R.bin("<",v684,v680) and R.bin("<=",v684,R.call(P["len"],v679))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v679,v684),R.num("10")) then
v682 = R.assign(v682,R.bin("+",v682,R.num("1")))
v683 = R.assign(v683,R.num("1"))
else
v683 = R.assign(v683,R.bin("+",v683,R.num("1")))
end
v684 = R.assign(v684,R.bin("+",v684,R.num("1")))
end
R.call(v295["add_diagnostic"],v644,v682,v683,v681)
v645 = R.assign(v645,true)
do return R["None"] end

end
return R.None
end end
error("no matching clause for lex_fail") end)
v643["lex_fail"] = v678
local v685
v685 = R.fn("lex_at_line_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v686 = R.patternArg(A,K,0,"st")

do
if ((not R.get(v686,R.num("3"))) or R.bin("!=",R.get(v686,R.num("4")),R.num("0"))) then
do return true end
end
local v687 = R.get(v686,R.num("0"))
local v688 = R.get(v686,R.num("2"))
local v689 = R.get(v686,R.num("1"))
local v690 = R.num("0")
while (R.bin("<=",v689,v688) and R.call(v652,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v687,v689))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v687,v689),R.num("9")) then
v690 = R.assign(v690,R.bin("+",v690,R.num("4")))
else
v690 = R.assign(v690,R.bin("+",v690,R.num("1")))
end
v689 = R.assign(v689,R.bin("+",v689,R.num("1")))
end
if R.bin(">",v689,v688) then
R.set(v686,R.num("1"),v689)
do return false end
end
local v691 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v687,v689)
if R.call(v654,v691) then
v689 = R.assign(v689,R.bin("+",v689,R.call(v656,v687,v689,v688)))
R.set(v686,R.num("1"),v689)
do return false end
end
if ((R.bin("==",v691,R.num("47")) and R.bin("<=",R.bin("+",v689,R.num("1")),v688)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v687,R.bin("+",v689,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v689,v688) and (not R.call(v654,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v687,v689)))) do
v689 = R.assign(v689,R.bin("+",v689,R.num("1")))
end
R.set(v686,R.num("1"),v689)
do return false end
end
local v692 = R.get(v686,R.num("6"))
local v693 = R.get(v692,R.bin("-",R.call(P["len"],v692),R.num("1")))
if R.bin(">",v690,v693) then
local v694 = R.get(v686,R.num("5"))
local v695 = R.bin("-",R.call(P["len"],v694),R.num("1"))
while (R.bin(">=",v695,R.num("0")) and R.bin("==",R.get(R.get(v694,v695),R.num("0")),"nl")) do
v695 = R.assign(v695,R.bin("-",v695,R.num("1")))
end
if (R.bin(">=",v695,R.num("0")) and (R.bin("==",R.get(R.get(v694,v695),R.num("1")),"|") or R.bin("==",R.get(R.get(v694,v695),R.num("1")),"||"))) then
R.set(v686,R.num("1"),v689)
R.set(v686,R.num("3"),false)
do return true end
end
R.call(P["push_back"],v692,v690)
R.call(v672,v686,"indent","",v689)
elseif R.bin("<",v690,v693) then
while (R.bin(">",R.call(P["len"],v692),R.num("1")) and R.bin("<",v690,R.get(v692,R.bin("-",R.call(P["len"],v692),R.num("1"))))) do
R.call(P["remove"],v692,R.bin("-",R.call(P["len"],v692),R.num("1")))
R.call(v672,v686,"dedent","",v689)
end
end
R.set(v686,R.num("1"),v689)
R.set(v686,R.num("3"),false)
do return true end

end
return R.None
end end
error("no matching clause for lex_at_line_start") end)
v643["lex_at_line_start"] = v685
local v696
v696 = R.fn("scan_one",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v697 = R.patternArg(A,K,0,"st")

do
local v698 = R.get(v697,R.num("0"))
local v699 = R.get(v697,R.num("2"))
local v700 = R.get(v697,R.num("1"))
local v701 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v700)
if R.call(v652,v701) then
R.set(v697,R.num("1"),R.bin("+",v700,R.num("1")))
do return R["None"] end
end
if R.call(v654,v701) then
if R.bin("==",R.get(v697,R.num("4")),R.num("0")) then
R.call(v672,v697,"nl","\n",v700)
R.set(v697,R.num("3"),true)
end
R.set(v697,R.num("1"),R.bin("+",v700,R.call(v656,v698,v700,v699)))
do return R["None"] end
end
if ((R.bin("==",v701,R.num("47")) and R.bin("<=",R.bin("+",v700,R.num("1")),v699)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v700,R.num("1"))),R.num("47"))) then
local v702 = v700
while (R.bin("<=",v702,v699) and (not R.call(v654,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v702)))) do
v702 = R.assign(v702,R.bin("+",v702,R.num("1")))
end
R.set(v697,R.num("1"),v702)
do return R["None"] end
end
if ((R.bin("==",v701,R.num("47")) and R.bin("<=",R.bin("+",v700,R.num("1")),v699)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v700,R.num("1"))),R.num("42"))) then
local v703 = R.bin("+",v700,R.num("2"))
while (R.bin("<=",R.bin("+",v703,R.num("1")),v699) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v703),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v703,R.num("1"))),R.num("47"))))) do
v703 = R.assign(v703,R.bin("+",v703,R.num("1")))
end
if R.bin(">",R.bin("+",v703,R.num("1")),v699) then
R.call(v678,v698,v700,"unterminated block comment")
do return R["None"] end
end
R.set(v697,R.num("1"),R.bin("+",v703,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v701,R.num("40")) and R.bin("<=",R.bin("+",v700,R.num("2")),v699)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v700,R.num("1"))),R.num("42"))) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v700,R.num("2"))),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v700,R.num("2"))),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v700,R.num("2"))),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v700,R.num("2"))),R.num("13")))) then
local v704 = R.bin("+",v700,R.num("2"))
while (R.bin("<=",R.bin("+",v704,R.num("1")),v699) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v704),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v704,R.num("1"))),R.num("41"))))) do
v704 = R.assign(v704,R.bin("+",v704,R.num("1")))
end
if R.bin(">",R.bin("+",v704,R.num("1")),v699) then
R.call(v678,v698,v700,"unterminated doc comment")
do return R["None"] end
end
R.call(v672,v697,"doc",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,R.bin("+",v700,R.num("2")),R.bin("-",v704,R.num("1"))),v700)
R.set(v697,R.num("1"),R.bin("+",v704,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v701,R.num("34")) and R.bin("<=",R.bin("+",v700,R.num("2")),v699)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v700,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v700,R.num("2"))),R.num("34"))) then
local v705 = R.bin("+",v700,R.num("3"))
local v706 = false
while R.bin("<=",R.bin("+",v705,R.num("2")),v699) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v705),R.num("92")) then
v705 = R.assign(v705,R.bin("+",v705,R.num("2")))
elseif ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v705),R.num("34")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v705,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v705,R.num("2"))),R.num("34"))) then
v705 = R.assign(v705,R.bin("+",v705,R.num("3")))
v706 = R.assign(v706,true)
break
else
v705 = R.assign(v705,R.bin("+",v705,R.num("1")))
end
end
if (not v706) then
R.call(v678,v698,v700,"unterminated multiline string")
do return R["None"] end
end
R.call(v672,v697,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,v700,R.bin("-",v705,R.num("1"))),v700)
R.set(v697,R.num("1"),v705)
do return R["None"] end
end
if R.bin("==",v701,R.num("34")) then
local v707 = R.bin("+",v700,R.num("1"))
local v708 = false
while R.bin("<=",v707,v699) do
local v709 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v707)
if R.bin("==",v709,R.num("92")) then
v707 = R.assign(v707,R.bin("+",v707,R.num("2")))
elseif R.bin("==",v709,R.num("34")) then
v707 = R.assign(v707,R.bin("+",v707,R.num("1")))
v708 = R.assign(v708,true)
break
else
v707 = R.assign(v707,R.bin("+",v707,R.num("1")))
end
end
if (not v708) then
R.call(v678,v698,v700,"unterminated string")
do return R["None"] end
end
R.call(v672,v697,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,v700,R.bin("-",v707,R.num("1"))),v700)
R.set(v697,R.num("1"),v707)
do return R["None"] end
end
if R.bin("==",v701,R.num("96")) then
local v710 = R.bin("+",v700,R.num("1"))
while (R.bin("<=",v710,v699) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v710),R.num("96"))) do
v710 = R.assign(v710,R.bin("+",v710,R.num("1")))
end
if R.bin(">",v710,v699) then
R.call(v678,v698,v700,"unterminated raw string")
do return R["None"] end
end
v710 = R.assign(v710,R.bin("+",v710,R.num("1")))
R.call(v672,v697,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,v700,R.bin("-",v710,R.num("1"))),v700)
R.set(v697,R.num("1"),v710)
do return R["None"] end
end
if R.call(v650,v701) then
local v711 = v700
while (R.bin("<=",v711,v699) and R.call(v650,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v711))) do
v711 = R.assign(v711,R.bin("+",v711,R.num("1")))
end
if ((R.bin("<=",R.bin("+",v711,R.num("1")),v699) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v711),R.num("46"))) and R.call(v650,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v711,R.num("1"))))) then
v711 = R.assign(v711,R.bin("+",v711,R.num("1")))
while (R.bin("<=",v711,v699) and R.call(v650,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v711))) do
v711 = R.assign(v711,R.bin("+",v711,R.num("1")))
end
end
if (R.bin("<=",v711,v699) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v711),R.num("101")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v711),R.num("69")))) then
local v712 = R.bin("+",v711,R.num("1"))
if (R.bin("<=",v712,v699) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v712),R.num("43")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v712),R.num("45")))) then
v712 = R.assign(v712,R.bin("+",v712,R.num("1")))
end
if (R.bin("<=",v712,v699) and R.call(v650,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v712))) then
v711 = R.assign(v711,v712)
while (R.bin("<=",v711,v699) and R.call(v650,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v711))) do
v711 = R.assign(v711,R.bin("+",v711,R.num("1")))
end
end
end
R.call(v672,v697,"num",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,v700,R.bin("-",v711,R.num("1"))),v700)
R.set(v697,R.num("1"),v711)
do return R["None"] end
end
if ((R.bin("==",v701,R.num("64")) and R.bin("<=",R.bin("+",v700,R.num("1")),v699)) and R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v700,R.num("1"))))) then
local v713 = R.bin("+",v700,R.num("1"))
while (R.bin("<=",v713,v699) and (R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v713)) or R.call(v650,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v713)))) do
v713 = R.assign(v713,R.bin("+",v713,R.num("1")))
end
R.call(v672,v697,"atom",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,v700,R.bin("-",v713,R.num("1"))),v700)
R.set(v697,R.num("1"),v713)
do return R["None"] end
end
if ((R.bin("==",v701,R.num("36")) and R.bin("<=",R.bin("+",v700,R.num("1")),v699)) and R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,R.bin("+",v700,R.num("1"))))) then
local v714 = R.bin("+",v700,R.num("1"))
while (R.bin("<=",v714,v699) and (R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v714)) or R.call(v650,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v714)))) do
v714 = R.assign(v714,R.bin("+",v714,R.num("1")))
end
R.call(v672,v697,"name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,v700,R.bin("-",v714,R.num("1"))),v700)
R.set(v697,R.num("1"),v714)
do return R["None"] end
end
if R.call(v648,v701) then
local v715 = v700
while (R.bin("<=",v715,v699) and (R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v715)) or R.call(v650,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v698,v715)))) do
v715 = R.assign(v715,R.bin("+",v715,R.num("1")))
end
R.call(v672,v697,"name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,v700,R.bin("-",v715,R.num("1"))),v700)
R.set(v697,R.num("1"),v715)
do return R["None"] end
end
local v716 = ""
if R.bin("<=",R.bin("+",v700,R.num("2")),v699) then
v716 = R.assign(v716,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,v700,R.bin("+",v700,R.num("2"))))
end
if R.bin("==",v716,"...") then
R.call(v672,v697,"op",v716,v700)
R.set(v697,R.num("1"),R.bin("+",v700,R.num("3")))
do return R["None"] end
end
local v717 = ""
if R.bin("<=",R.bin("+",v700,R.num("1")),v699) then
v717 = R.assign(v717,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,v700,R.bin("+",v700,R.num("1"))))
end
if ((((((((((((((R.bin("==",v717,":=") or R.bin("==",v717,"=>")) or R.bin("==",v717,"==")) or R.bin("==",v717,"!=")) or R.bin("==",v717,">=")) or R.bin("==",v717,"<=")) or R.bin("==",v717,"&&")) or R.bin("==",v717,"||")) or R.bin("==",v717,"->")) or R.bin("==",v717,"<-")) or R.bin("==",v717,"..")) or R.bin("==",v717,"**")) or R.bin("==",v717,"<>")) or R.bin("==",v717,"::")) or R.bin("==",v717,"\\\\")) then
R.call(v672,v697,"op",v717,v700)
R.set(v697,R.num("1"),R.bin("+",v700,R.num("2")))
do return R["None"] end
end
local v718 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,v700,v700)
if ((R.bin("==",v718,"(") or R.bin("==",v718,"[")) or R.bin("==",v718,"{")) then
R.set(v697,R.num("4"),R.bin("+",R.get(v697,R.num("4")),R.num("1")))
elseif ((R.bin("==",v718,")") or R.bin("==",v718,"]")) or R.bin("==",v718,"}")) then
R.set(v697,R.num("4"),R.bin("-",R.get(v697,R.num("4")),R.num("1")))
end
R.call(v672,v697,"op",v718,v700)
R.set(v697,R.num("1"),R.bin("+",v700,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for scan_one") end)
v643["scan_one"] = v696
local v719
v719 = R.fn("lex",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v720 = R.patternArg(A,K,0,"src")

do
v645 = R.assign(v645,false)
v720 = R.assign(v720,R.call(v25["expand_macros"],v720))
local v721 = R.list(v720,R.num("1"),R.call(P["len"],v720),true,R.num("0"),R.list(),R.list(R.num("0")),R.call(v660,v720))
while (R.bin("<=",R.get(v721,R.num("1")),R.get(v721,R.num("2"))) and (not v645)) do
local v722 = R.call(v685,v721)
if ((v722 and R.bin("<=",R.get(v721,R.num("1")),R.get(v721,R.num("2")))) and (not v645)) then
R.call(v696,v721)
end
end
if v645 then
do return R.list(R.list("eof","",R.num("1"),R.num("1"))) end
end
local v723 = R.get(v721,R.num("5"))
if (R.bin("==",R.call(P["len"],v723),R.num("0")) or R.bin("!=",R.get(R.get(v723,R.bin("-",R.call(P["len"],v723),R.num("1"))),R.num("0")),"nl")) then
R.call(v672,v721,"nl","\n",R.bin("+",R.get(v721,R.num("2")),R.num("1")))
end
local v724 = R.get(v721,R.num("6"))
while R.bin(">",R.call(P["len"],v724),R.num("1")) do
R.call(P["remove"],v724,R.bin("-",R.call(P["len"],v724),R.num("1")))
R.call(v672,v721,"dedent","",R.bin("+",R.get(v721,R.num("2")),R.num("1")))
end
R.call(v672,v721,"eof","",R.bin("+",R.get(v721,R.num("2")),R.num("1")))
do return v723 end

end
return R.None
end end
error("no matching clause for lex") end)
v643["lex"] = v719
end
local v725 = {__module=true}
do
local v726
local v727
local v728
local v729
local v730
local v731
local v732
local v733
local v734
v726 = R.fn("module_loaded",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v735 = R.patternArg(A,K,0,"root")
local v736 = R.patternArg(A,K,1,"ctx")

do
for v737 in R.iter(R.get(v736,R.num("3"))) do
if true then
local v738 = v737

if R.bin("==",R.get(v738,R.num("0")),v735) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loaded") end)
v725["module_loaded"] = v726
v727 = R.fn("module_loading",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v739 = R.patternArg(A,K,0,"root")
local v740 = R.patternArg(A,K,1,"ctx")

do
for v741 in R.iter(R.get(v740,R.num("13"))) do
if true then
local v742 = v741

if R.bin("==",v742,v739) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loading") end)
v725["module_loading"] = v727
v728 = R.fn("read_module_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir"},false,false) then
local v743 = R.patternArg(A,K,0,"root")
local v744 = R.patternArg(A,K,1,"dir")

do
local v745 = R.bin("+",R.bin("+",R.bin("+",v744,"/"),v743),".simp")
local v746 = R.call(P["read_file"],v745)
if (not R.call(P["is_err"],v746)) then
do return R.list(R.call(P["unwrap"],v746),v745) end
end
local v747 = R.bin("+",R.bin("+",R.bin("+",v744,"/"),v743),"/mod.simp")
local v748 = R.call(P["read_file"],v747)
if R.call(P["is_err"],v748) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","missing module ",v743),": "),R.call(R["str"],R.call(P["unwrap_err"],v748))))
end
do return R.list(R.call(P["unwrap"],v748),v747) end

end
return R.None
end end
error("no matching clause for read_module_source") end)
v725["read_module_source"] = v728
v729 = R.fn("collect_inline_mods",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v749 = R.patternArg(A,K,0,"stmts")
local v750 = R.patternArg(A,K,1,"out")

do
for v751 in R.iter(v749) do
if true then
local v752 = v751

if R.bin("==",R.get(v752,R.num("0")),"mod") then
R.call(P["push_back"],v750,R.get(v752,R.num("1")))
R.call(v729,R.get(v752,R.num("2")),v750)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_inline_mods") end)
v725["collect_inline_mods"] = v729
v730 = R.fn("name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v753 = R.patternArg(A,K,0,"items")
local v754 = R.patternArg(A,K,1,"want")

do
for v755 in R.iter(v753) do
if true then
local v756 = v755

if R.bin("==",v756,v754) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for name_in_list") end)
v725["name_in_list"] = v730
v731 = R.fn("load_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir","ctx"},false,false) then
local v757 = R.patternArg(A,K,0,"root")
local v758 = R.patternArg(A,K,1,"dir")
local v759 = R.patternArg(A,K,2,"ctx")

do
if R.call(v726,v757,v759) then
do return R["None"] end
end
if R.call(v727,v757,v759) then
R.call(v295["fail"],R.bin("+","import cycle at module ",v757))
end
R.call(P["push_back"],R.get(v759,R.num("13")),v757)
local v760 = R.call(v728,v757,v758)
local v761 = R.get(v760,R.num("0"))
R.call(v643["set_lex_file"],R.get(v760,R.num("1")))
R.call(v295["set_source_file"],R.get(v760,R.num("1")))
local v762 = R.call(v643["lex"],v761)
local v763 = R.list(v762,R.num("0"),false,R.list())
local v764 = R.call(v295["parse_program"],v763)
R.call(v734,v764,v758,v759)
R.call(P["remove"],R.get(v759,R.num("13")),R.bin("-",R.call(P["len"],R.get(v759,R.num("13"))),R.num("1")))
R.call(P["push_back"],R.get(v759,R.num("3")),R.list(v757,v764,v761))
do return R["None"] end

end
return R.None
end end
error("no matching clause for load_module") end)
v725["load_module"] = v731
v732 = R.fn("package_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v765 = R.patternArg(A,K,0,"root")
local v766 = R.patternArg(A,K,1,"ctx")

do
if R.bin("<=",R.call(P["len"],v766),R.num("14")) then
do return false end
end
do return R.call(v730,R.get(v766,R.num("14")),v765) end

end
return R.None
end end
error("no matching clause for package_root") end)
v725["package_root"] = v732
v733 = R.fn("resolve_uses_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx","inline_names"},false,false) then
local v767 = R.patternArg(A,K,0,"stmts")
local v768 = R.patternArg(A,K,1,"dir")
local v769 = R.patternArg(A,K,2,"ctx")
local v770 = R.patternArg(A,K,3,"inline_names")

do
for v771 in R.iter(v767) do
if true then
local v772 = v771

if R.bin("==",R.get(v772,R.num("0")),"use") then
local v773 = R.get(v772,R.num("1"))
if R.bin(">",R.call(P["len"],v773),R.num("0")) then
local v774 = R.get(R.get(v773,R.num("0")),R.num("1"))
if ((R.bin("!=",v774,"FunTools") and (not R.call(v730,v770,v774))) and (not R.call(v732,v774,v769))) then
R.call(v731,v774,v768,v769)
end
end
elseif R.bin("==",R.get(v772,R.num("0")),"mod") then
R.call(v733,R.get(v772,R.num("2")),v768,v769,v770)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses_with") end)
v725["resolve_uses_with"] = v733
v734 = R.fn("resolve_uses",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx"},false,false) then
local v775 = R.patternArg(A,K,0,"stmts")
local v776 = R.patternArg(A,K,1,"dir")
local v777 = R.patternArg(A,K,2,"ctx")

do
local v778 = R.list()
R.call(v729,v775,v778)
R.call(v733,v775,v776,v777,v778)
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses") end)
v725["resolve_uses"] = v734
end
local v779 = {__module=true}
do
local v780
local v781
local v782
local v783
local v784
local v785
local v786
local v787
local v788
local v789
local v790
local v791
local v792
local v793
local v794
local v795
local v796
local v797
local v798
v780 = R.fn("in_type_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v799 = R.patternArg(A,K,0,"items")
local v800 = R.patternArg(A,K,1,"want")

do
for v801 in R.iter(v799) do
if true then
local v802 = v801

if R.bin("==",v802,v800) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_type_list") end)
v779["in_type_list"] = v780
v781 = R.fn("type_starts_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v803 = R.patternArg(A,K,0,"s")

do
do return (R.bin(">",R.call(P["len"],v803),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v803,R.num("1"),R.num("1")),"'")) end

end
return R.None
end end
error("no matching clause for type_starts_quote") end)
v779["type_starts_quote"] = v781
v782 = R.fn("type_text_slice",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","start","stop"},false,false) then
local v804 = R.patternArg(A,K,0,"items")
local v805 = R.patternArg(A,K,1,"start")
local v806 = R.patternArg(A,K,2,"stop")

do
local v807 = R.list()
local v808 = v805
while (R.bin("<",v808,v806) and R.bin("<",v808,R.call(P["len"],v804))) do
R.call(P["push_back"],v807,R.get(v804,v808))
v808 = R.assign(v808,R.bin("+",v808,R.num("1")))
end
do return v807 end

end
return R.None
end end
error("no matching clause for type_text_slice") end)
v779["type_text_slice"] = v782
v783 = R.fn("normalize_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens"},false,false) then
local v809 = R.patternArg(A,K,0,"tokens")

do
local v810 = R.list()
local v811 = R.num("0")
while R.bin("<",v811,R.call(P["len"],v809)) do
local v812 = R.get(v809,v811)
if ((R.bin("==",v812,"'") and R.bin("<",R.bin("+",v811,R.num("1")),R.call(P["len"],v809))) and R.bin("!=",R.get(v809,R.bin("+",v811,R.num("1"))),"(")) then
R.call(P["push_back"],v810,R.bin("+","'",R.get(v809,R.bin("+",v811,R.num("1")))))
v811 = R.assign(v811,R.bin("+",v811,R.num("2")))
else
R.call(P["push_back"],v810,v812)
v811 = R.assign(v811,R.bin("+",v811,R.num("1")))
end
end
do return v810 end

end
return R.None
end end
error("no matching clause for normalize_type_tokens") end)
v779["normalize_type_tokens"] = v783
v784 = R.fn("find_type_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"aliases","name"},false,false) then
local v813 = R.patternArg(A,K,0,"aliases")
local v814 = R.patternArg(A,K,1,"name")

do
for v815 in R.iter(v813) do
if true then
local v816 = v815

if R.bin("==",R.get(v816,R.num("0")),v814) then
do return v816 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for find_type_alias") end)
v779["find_type_alias"] = v784
v785 = R.fn("alias_param_index",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","tok"},false,false) then
local v817 = R.patternArg(A,K,0,"params")
local v818 = R.patternArg(A,K,1,"tok")

do
local v819 = R.num("0")
while R.bin("<",v819,R.call(P["len"],v817)) do
if R.bin("==",R.get(v817,v819),v818) then
do return v819 end
end
v819 = R.assign(v819,R.bin("+",v819,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for alias_param_index") end)
v779["alias_param_index"] = v785
v786 = R.fn("type_quote_arg",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v820 = R.patternArg(A,K,0,"body")

do
if R.bin("==",R.call(P["len"],v820),R.num("0")) then
do return R.list() end
end
local v821 = false
local v822 = R.num("0")
for v823 in R.iter(v820) do
if true then
local v824 = v823

if (R.bin("==",v824,"(") or R.bin("==",v824,"[")) then
v822 = R.assign(v822,R.bin("+",v822,R.num("1")))
elseif (R.bin("==",v824,")") or R.bin("==",v824,"]")) then
v822 = R.assign(v822,R.bin("-",v822,R.num("1")))
elseif (R.bin("==",v824,"|") and R.bin("==",v822,R.num("0"))) then
v821 = R.assign(v821,true)
end
end end
if (v821 or R.bin("==",R.get(v820,R.num("0")),"(")) then
local v825 = R.list("'","(")
for v826 in R.iter(v820) do
if true then
local v827 = v826

R.call(P["push_back"],v825,v827)
end end
R.call(P["push_back"],v825,")")
do return v825 end
end
if R.call(v781,R.get(v820,R.num("0"))) then
do return v820 end
end
local v828 = R.list(R.bin("+","'",R.get(v820,R.num("0"))))
local v829 = R.num("1")
while R.bin("<",v829,R.call(P["len"],v820)) do
R.call(P["push_back"],v828,R.get(v820,v829))
v829 = R.assign(v829,R.bin("+",v829,R.num("1")))
end
do return v828 end

end
return R.None
end end
error("no matching clause for type_quote_arg") end)
v779["type_quote_arg"] = v786
v787 = R.fn("type_group_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","open_at"},false,false) then
local v830 = R.patternArg(A,K,0,"tokens")
local v831 = R.patternArg(A,K,1,"open_at")

do
local v832 = R.num("0")
local v833 = v831
while R.bin("<",v833,R.call(P["len"],v830)) do
if R.bin("==",R.get(v830,v833),"(") then
v832 = R.assign(v832,R.bin("+",v832,R.num("1")))
elseif R.bin("==",R.get(v830,v833),")") then
v832 = R.assign(v832,R.bin("-",v832,R.num("1")))
if R.bin("==",v832,R.num("0")) then
do return v833 end
end
end
v833 = R.assign(v833,R.bin("+",v833,R.num("1")))
end
do return R.bin("-",R.call(P["len"],v830),R.num("1")) end

end
return R.None
end end
error("no matching clause for type_group_end") end)
v779["type_group_end"] = v787
v788 = R.fn("expand_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars","depth"},false,false) then
local v834 = R.patternArg(A,K,0,"tokens")
local v835 = R.patternArg(A,K,1,"aliases")
local v836 = R.patternArg(A,K,2,"vars")
local v837 = R.patternArg(A,K,3,"depth")

do
if (R.bin(">",v837,R.num("32")) or R.bin("==",R.call(P["len"],v835),R.num("0"))) then
do return v834 end
end
local v838 = R.list()
local v839 = R.num("0")
while R.bin("<",v839,R.call(P["len"],v834)) do
local v840 = R.get(v834,v839)
if ((R.bin("==",v840,"'") and R.bin("<",R.bin("+",v839,R.num("1")),R.call(P["len"],v834))) and R.bin("==",R.get(v834,R.bin("+",v839,R.num("1"))),"(")) then
local v841 = R.call(v787,v834,R.bin("+",v839,R.num("1")))
local v842 = R.call(v782,v834,R.bin("+",v839,R.num("2")),v841)
R.call(P["push_back"],v838,"'")
R.call(P["push_back"],v838,"(")
for v843 in R.iter(R.call(v788,v842,v835,v836,R.bin("+",v837,R.num("1")))) do
if true then
local v844 = v843

R.call(P["push_back"],v838,v844)
end end
R.call(P["push_back"],v838,")")
v839 = R.assign(v839,R.bin("+",v841,R.num("1")))
elseif (R.call(v781,v840) and R.bin(">",R.call(P["len"],v840),R.num("1"))) then
local v845 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v840,R.num("2"),R.call(P["len"],v840))
local v846 = R.list()
if (not R.call(v780,v836,v845)) then
v846 = R.assign(v846,R.call(v784,v835,v845))
end
if (R.bin(">",R.call(P["len"],v846),R.num("0")) and R.bin("==",R.call(P["len"],R.get(v846,R.num("1"))),R.num("0"))) then
local v847 = R.call(v788,R.get(v846,R.num("2")),v835,v836,R.bin("+",v837,R.num("1")))
for v848 in R.iter(R.call(v786,v847)) do
if true then
local v849 = v848

R.call(P["push_back"],v838,v849)
end end
v839 = R.assign(v839,R.bin("+",v839,R.num("1")))
else
R.call(P["push_back"],v838,v840)
v839 = R.assign(v839,R.bin("+",v839,R.num("1")))
end
else
local v850 = R.call(v784,v835,v840)
if R.bin("==",R.call(P["len"],v850),R.num("0")) then
R.call(P["push_back"],v838,v840)
v839 = R.assign(v839,R.bin("+",v839,R.num("1")))
elseif R.bin("==",R.call(P["len"],R.get(v850,R.num("1"))),R.num("0")) then
for v851 in R.iter(R.call(v788,R.get(v850,R.num("2")),v835,v836,R.bin("+",v837,R.num("1")))) do
if true then
local v852 = v851

R.call(P["push_back"],v838,v852)
end end
v839 = R.assign(v839,R.bin("+",v839,R.num("1")))
else
local v853 = R.call(P["len"],R.get(v850,R.num("1")))
local v854 = R.list()
local v855 = R.bin("+",v839,R.num("1"))
while (R.bin("<",R.call(P["len"],v854),v853) and R.bin("<",v855,R.call(P["len"],v834))) do
if ((R.bin("==",R.get(v834,v855),"'") and R.bin("<",R.bin("+",v855,R.num("1")),R.call(P["len"],v834))) and R.bin("==",R.get(v834,R.bin("+",v855,R.num("1"))),"(")) then
local v856 = R.call(v787,v834,R.bin("+",v855,R.num("1")))
R.call(P["push_back"],v854,R.call(v782,v834,v855,R.bin("+",v856,R.num("1"))))
v855 = R.assign(v855,R.bin("+",v856,R.num("1")))
else
R.call(P["push_back"],v854,R.list(R.get(v834,v855)))
v855 = R.assign(v855,R.bin("+",v855,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v854),v853) then
local v857 = R.list()
for v858 in R.iter(R.get(v850,R.num("2"))) do
if true then
local v859 = v858

local v860 = R.call(v785,R.get(v850,R.num("1")),v859)
if R.bin(">=",v860,R.num("0")) then
for v861 in R.iter(R.call(v788,R.get(v854,v860),v835,v836,R.bin("+",v837,R.num("1")))) do
if true then
local v862 = v861

R.call(P["push_back"],v857,v862)
end end
else
R.call(P["push_back"],v857,v859)
end
end end
for v863 in R.iter(R.call(v788,v857,v835,v836,R.bin("+",v837,R.num("1")))) do
if true then
local v864 = v863

R.call(P["push_back"],v838,v864)
end end
v839 = R.assign(v839,v855)
else
R.call(P["push_back"],v838,v840)
v839 = R.assign(v839,R.bin("+",v839,R.num("1")))
end
end
end
end
do return v838 end

end
return R.None
end end
error("no matching clause for expand_type_tokens") end)
v779["expand_type_tokens"] = v788
v789 = R.fn("ts_peek",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v865 = R.patternArg(A,K,0,"ts")

do
local v866 = R.get(v865,R.num("0"))
local v867 = R.get(v865,R.num("1"))
if R.bin("<",v867,R.call(P["len"],v866)) then
do return R.get(v866,v867) end
end
do return "" end

end
return R.None
end end
error("no matching clause for ts_peek") end)
v779["ts_peek"] = v789
v790 = R.fn("ts_next",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v868 = R.patternArg(A,K,0,"ts")

do
local v869 = R.call(v789,v868)
R.set(v868,R.num("1"),R.bin("+",R.get(v868,R.num("1")),R.num("1")))
do return v869 end

end
return R.None
end end
error("no matching clause for ts_next") end)
v779["ts_next"] = v790
v791 = R.fn("parse_type_union",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v870 = R.patternArg(A,K,0,"ts")

do
local v871 = R.list(R.call(v792,v870,R.call(v790,v870)))
while R.bin("==",R.call(v789,v870),"|") do
R.call(v790,v870)
R.call(P["push_back"],v871,R.call(v792,v870,R.call(v790,v870)))
end
if R.bin("==",R.call(P["len"],v871),R.num("1")) then
do return R.get(v871,R.num("0")) end
end
do return R.list("type","|",v871,R.list()) end

end
return R.None
end end
error("no matching clause for parse_type_union") end)
v779["parse_type_union"] = v791
v792 = R.fn("parse_type_from",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts","first"},false,false) then
local v872 = R.patternArg(A,K,0,"ts")
local v873 = R.patternArg(A,K,1,"first")

do
local v874 = R.list()
local v875 = R.list()
local v876 = (((R.bin("==",v873,"List") or R.bin("==",v873,"Option")) or R.bin("==",v873,"Iterable")) or R.bin("==",v873,"Iterator"))
while R.call(v781,R.call(v789,v872)) do
local v877 = R.call(v790,v872)
local v878 = R.list()
if (R.bin("==",v877,"'") and R.bin("==",R.call(v789,v872),"(")) then
R.call(v790,v872)
v878 = R.assign(v878,R.call(v791,v872))
if R.bin("==",R.call(v789,v872),")") then
R.call(v790,v872)
end
elseif v876 then
v878 = R.assign(v878,R.call(v792,v872,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v877,R.num("2"),R.call(P["len"],v877))))
else
v878 = R.assign(v878,R.list("type",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v877,R.num("2"),R.call(P["len"],v877)),R.list(),R.list()))
end
R.call(P["push_back"],v874,v878)
if v876 then
break
end
end
if R.bin("==",R.call(v789,v872),"%") then
R.call(v790,v872)
if R.bin("==",R.call(v789,v872),"{") then
R.call(v790,v872)
end
while (R.bin("!=",R.call(v789,v872),"}") and R.bin("!=",R.call(v789,v872),"")) do
R.call(P["push_back"],v875,R.call(v790,v872))
if R.bin("==",R.call(v789,v872),",") then
R.call(v790,v872)
end
end
if R.bin("==",R.call(v789,v872),"}") then
R.call(v790,v872)
end
end
if R.bin("==",R.call(v789,v872),"?") then
R.call(v790,v872)
v873 = R.assign(v873,R.bin("+",v873,"?"))
end
do return R.list("type",v873,v874,v875) end

end
return R.None
end end
error("no matching clause for parse_type_from") end)
v779["parse_type_from"] = v792
v793 = R.fn("hex_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v879 = R.patternArg(A,K,0,"n")

do
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v879,R.num("1")),R.bin("+",v879,R.num("1"))) end

end
return R.None
end end
error("no matching clause for hex_digit") end)
v779["hex_digit"] = v793
v794 = R.fn("encode_map_key",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"k"},false,false) then
local v880 = R.patternArg(A,K,0,"k")

do
if R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v880,R.num("1"),R.num("1")),"\"") then
do return v880 end
end
local v881 = "s"
local v882 = R.num("2")
local v883 = R.bin("-",R.call(P["len"],v880),R.num("1"))
while R.bin("<=",v882,v883) do
local v884 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v880,v882)
if (R.bin("==",v884,R.num("92")) and R.bin("<=",R.bin("+",v882,R.num("1")),v883)) then
v882 = R.assign(v882,R.bin("+",v882,R.num("1")))
v884 = R.assign(v884,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v880,v882))
if R.bin("==",v884,R.num("110")) then
v884 = R.assign(v884,R.num("10"))
elseif R.bin("==",v884,R.num("116")) then
v884 = R.assign(v884,R.num("9"))
elseif R.bin("==",v884,R.num("114")) then
v884 = R.assign(v884,R.num("13"))
end
end
local v885 = R.num("0")
local v886 = v884
while R.bin(">=",v886,R.num("16")) do
v886 = R.assign(v886,R.bin("-",v886,R.num("16")))
v885 = R.assign(v885,R.bin("+",v885,R.num("1")))
end
v881 = R.assign(v881,R.bin("+",R.bin("+",v881,R.call(v793,v885)),R.call(v793,v886)))
v882 = R.assign(v882,R.bin("+",v882,R.num("1")))
end
do return v881 end

end
return R.None
end end
error("no matching clause for encode_map_key") end)
v779["encode_map_key"] = v794
v795 = R.fn("encode_type_node",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","vars","is_arg"},false,false) then
local v887 = R.patternArg(A,K,0,"node")
local v888 = R.patternArg(A,K,1,"vars")
local v889 = R.patternArg(A,K,2,"is_arg")

do
local v890 = R.get(v887,R.num("1"))
if (v889 and R.call(v780,v888,R.bin("+","'",v890))) then
do return R.bin("+","'",v890) end
end
local v891 = R.get(v887,R.num("2"))
local v892 = R.get(v887,R.num("3"))
if R.bin(">",R.call(P["len"],v892),R.num("0")) then
local v893 = R.list()
for v894 in R.iter(v892) do
if true then
local v895 = v894

R.call(P["push_back"],v893,R.call(v794,v895))
end end
do return R.bin("+",R.bin("+",R.bin("+",v890,"%{"),R.call(P["join"],v893,",")),"}") end
end
if R.bin("==",R.call(P["len"],v891),R.num("0")) then
do return v890 end
end
local v896 = R.list()
for v897 in R.iter(v891) do
if true then
local v898 = v897

R.call(P["push_back"],v896,R.call(v795,v898,v888,true))
end end
if R.bin("==",v890,"|") then
do return R.call(P["join"],v896,"|") end
end
do return R.bin("+",R.bin("+",R.bin("+",v890,"["),R.call(P["join"],v896,",")),"]") end

end
return R.None
end end
error("no matching clause for encode_type_node") end)
v779["encode_type_node"] = v795
v796 = R.fn("type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v899 = R.patternArg(A,K,0,"tokens")
local v900 = R.patternArg(A,K,1,"aliases")
local v901 = R.patternArg(A,K,2,"vars")

do
local v902 = R.call(v783,v899)
do return R.call(v788,v902,v900,v901,R.num("0")) end

end
return R.None
end end
error("no matching clause for type_tokens") end)
v779["type_tokens"] = v796
v797 = R.fn("type_encode",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v903 = R.patternArg(A,K,0,"tokens")
local v904 = R.patternArg(A,K,1,"aliases")
local v905 = R.patternArg(A,K,2,"vars")

do
local v906 = R.call(v796,v903,v904,v905)
if R.bin("==",R.call(P["len"],v906),R.num("0")) then
do return "" end
end
local v907 = R.list(v906,R.num("0"))
local v908 = R.call(v791,v907)
do return R.call(v795,v908,v905,false) end

end
return R.None
end end
error("no matching clause for type_encode") end)
v779["type_encode"] = v797
v798 = R.fn("type_display",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v909 = R.patternArg(A,K,0,"tokens")
local v910 = R.patternArg(A,K,1,"aliases")
local v911 = R.patternArg(A,K,2,"vars")

do
local v912 = R.call(v796,v909,v910,v911)
do return R.call(P["join"],v912,"") end

end
return R.None
end end
error("no matching clause for type_display") end)
v779["type_display"] = v798
end
local v913 = {__module=true}
do
local v914
local v915
local v916
local v917
local v918
local v919
local v920
local v921
local v922
local v923
local v924
local v925
local v926
local v927
local v928
local v929
local v930
local v931
local v932
local v933
local v934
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
v914 = R.fn("builtin_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list("Lua","print","str","Some","Ok","Err","chan","channel","spawn","join","send","recv","receive","close","select","yield","C","cdef","loadlib","cstr","cwd","path_exists","make_dir","remove_tree","list_dir","copy_file","sha256","shell_quote","run_command","filter","map","transform","size","len","empty","all","any","for_each","sum","reduce","fold","collect","enumerate","range","zip","keys","values","at","front","back","capacity","reserve","shrink_to_fit","insert","push_back","push_front","push","append","emplace_back","remove","pop_back","pop_front","pop","erase","clear","resize","extend","assign","slice","swap","reverse","sort","sorted","find_if","find","contains","count","split","join","lower","upper","trim","trim_start","trim_end","starts_with","ends_with","replace","utf8_len","utf8_chars","utf8_slice","is_some","is_none","is_ok","is_err","ok","err","unwrap","unwrap_err","expect","expect_err","unwrap_or","unwrap_or_else","map_err","and_then","or_else","or","ok_or","ok_or_else","is_some_and","is_ok_and","inspect","map_or","map_or_else","flatten","flat_map","filter_map","partition","group_by","unique","take","skip","take_while","skip_while","min_by","max_by","sort_by","index_of","sum_by","entries","has_key","get_or","merge","map_values","put","update","abs","min","max","clamp","floor","ceil","round","gcd","divmod","parse_int","parse_decimal","sqrt","pow","random","random_int","random_seed","cli_args","env","read_file","write_file","read_stdin","exit","path_join","path_dirname","path_basename","path_ext") end

end
return R.None
end end
error("no matching clause for builtin_list") end)
v913["builtin_list"] = v914
v915 = R.fn("in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v971 = R.patternArg(A,K,0,"items")
local v972 = R.patternArg(A,K,1,"want")

do
for v973 in R.iter(v971) do
if true then
local v974 = v973

if R.bin("==",v974,v972) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_list") end)
v913["in_list"] = v915
v916 = R.fn("is_builtin",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v975 = R.patternArg(A,K,0,"name")

do
do return R.call(v915,R.call(v914),v975) end

end
return R.None
end end
error("no matching clause for is_builtin") end)
v913["is_builtin"] = v916
v917 = R.fn("builtin_ref",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v976 = R.patternArg(A,K,0,"name")

do
if (((((((((((((((((((((((((((R.bin("==",v976,"Lua") or R.bin("==",v976,"print")) or R.bin("==",v976,"str")) or R.bin("==",v976,"Some")) or R.bin("==",v976,"Ok")) or R.bin("==",v976,"Err")) or R.bin("==",v976,"chan")) or R.bin("==",v976,"channel")) or R.bin("==",v976,"spawn")) or R.bin("==",v976,"send")) or R.bin("==",v976,"recv")) or R.bin("==",v976,"receive")) or R.bin("==",v976,"close")) or R.bin("==",v976,"select")) or R.bin("==",v976,"yield")) or R.bin("==",v976,"C")) or R.bin("==",v976,"cdef")) or R.bin("==",v976,"loadlib")) or R.bin("==",v976,"cstr")) or R.bin("==",v976,"cwd")) or R.bin("==",v976,"path_exists")) or R.bin("==",v976,"make_dir")) or R.bin("==",v976,"remove_tree")) or R.bin("==",v976,"list_dir")) or R.bin("==",v976,"copy_file")) or R.bin("==",v976,"sha256")) or R.bin("==",v976,"shell_quote")) or R.bin("==",v976,"run_command")) then
do return R.bin("+",R.bin("+","R[",R.call(v937,v976)),"]") end
end
do return R.bin("+",R.bin("+","P[",R.call(v937,v976)),"]") end

end
return R.None
end end
error("no matching clause for builtin_ref") end)
v913["builtin_ref"] = v917
v918 = R.fn("is_user_fn",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v977 = R.patternArg(A,K,0,"name")
local v978 = R.patternArg(A,K,1,"ctx")

do
do return R.call(v915,R.get(v978,R.num("0")),v977) end

end
return R.None
end end
error("no matching clause for is_user_fn") end)
v913["is_user_fn"] = v918
v919 = R.fn("add_local_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"out","name"},false,false) then
local v979 = R.patternArg(A,K,0,"out")
local v980 = R.patternArg(A,K,1,"name")

do
if (not R.call(v915,v979,v980)) then
R.call(P["push_back"],v979,v980)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_local_name") end)
v913["add_local_name"] = v919
v920 = R.fn("collect_pat_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","out"},false,false) then
local v981 = R.patternArg(A,K,0,"pat")
local v982 = R.patternArg(A,K,1,"out")

do
local v983 = R.get(v981,R.num("0"))
if R.bin("==",v983,"pann") then
R.call(v920,R.get(v981,R.num("1")),v982)
elseif R.bin("==",v983,"pvar") then
R.call(v919,v982,R.get(v981,R.num("1")))
elseif R.bin("==",v983,"plist") then
for v984 in R.iter(R.get(v981,R.num("1"))) do
if true then
local v985 = v984

R.call(v920,v985,v982)
end end
for v986 in R.iter(R.get(v981,R.num("2"))) do
if true then
local v987 = v986

R.call(v920,v987,v982)
end end
elseif R.bin("==",v983,"ptag") then
for v988 in R.iter(R.get(v981,R.num("2"))) do
if true then
local v989 = v988

R.call(v920,v989,v982)
end end
elseif R.bin("==",v983,"ptuple") then
for v990 in R.iter(R.get(v981,R.num("1"))) do
if true then
local v991 = v990

R.call(v920,v991,v982)
end end
elseif R.bin("==",v983,"pmap") then
for v992 in R.iter(R.get(v981,R.num("2"))) do
if true then
local v993 = v992

R.call(v921,v993,v982)
end end
for v994 in R.iter(R.get(v981,R.num("3"))) do
if true then
local v995 = v994

R.call(v920,v995,v982)
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_pat_locals") end)
v913["collect_pat_locals"] = v920
v921 = R.fn("collect_expr_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","out"},false,false) then
local v996 = R.patternArg(A,K,0,"node")
local v997 = R.patternArg(A,K,1,"out")

do
local v998 = R.get(v996,R.num("0"))
if R.bin("==",v998,"closure") then
for v999 in R.iter(R.get(v996,R.num("1"))) do
if true then
local v1000 = v999

R.call(v920,v1000,v997)
end end
if (R.bin(">",R.call(P["len"],v996),R.num("3")) and R.bin(">",R.call(P["len"],R.get(v996,R.num("3"))),R.num("0"))) then
R.call(v920,R.get(v996,R.num("3")),v997)
end
if (R.bin(">",R.call(P["len"],v996),R.num("4")) and R.bin(">",R.call(P["len"],R.get(v996,R.num("4"))),R.num("0"))) then
R.call(v920,R.get(v996,R.num("4")),v997)
end
R.call(v922,R.get(v996,R.num("2")),v997)
elseif R.bin("==",v998,"decorate") then
for v1001 in R.iter(R.get(v996,R.num("1"))) do
if true then
local v1002 = v1001

R.call(v921,v1002,v997)
end end
R.call(v921,R.get(v996,R.num("2")),v997)
elseif R.bin("==",v998,"ifexpr") then
for v1003 in R.iter(R.get(v996,R.num("1"))) do
if true then
local v1004 = v1003

R.call(v921,R.get(v1004,R.num("0")),v997)
R.call(v922,R.get(v1004,R.num("1")),v997)
end end
R.call(v922,R.get(v996,R.num("2")),v997)
elseif R.bin("==",v998,"matchexpr") then
for v1005 in R.iter(R.get(v996,R.num("1"))) do
if true then
local v1006 = v1005

R.call(v921,v1006,v997)
end end
for v1007 in R.iter(R.get(v996,R.num("2"))) do
if true then
local v1008 = v1007

R.call(v920,R.get(v1008,R.num("0")),v997)
for v1009 in R.iter(R.get(v1008,R.num("1"))) do
if true then
local v1010 = v1009

R.call(v921,v1010,v997)
end end
R.call(v922,R.get(v1008,R.num("2")),v997)
end end
elseif R.bin("==",v998,"loopexpr") then
R.call(v921,R.get(v996,R.num("2")),v997)
if R.bin(">",R.call(P["len"],R.get(v996,R.num("3"))),R.num("0")) then
R.call(v920,R.get(v996,R.num("3")),v997)
end
if R.bin(">",R.call(P["len"],R.get(v996,R.num("4"))),R.num("0")) then
R.call(v921,R.get(v996,R.num("4")),v997)
end
R.call(v922,R.get(v996,R.num("5")),v997)
elseif R.bin("==",v998,"call") then
R.call(v921,R.get(v996,R.num("1")),v997)
for v1011 in R.iter(R.get(v996,R.num("2"))) do
if true then
local v1012 = v1011

R.call(v921,v1012,v997)
end end
elseif R.bin("==",v998,"field") then
R.call(v921,R.get(v996,R.num("1")),v997)
elseif R.bin("==",v998,"index") then
R.call(v921,R.get(v996,R.num("1")),v997)
R.call(v921,R.get(v996,R.num("2")),v997)
elseif (R.bin("==",v998,"list") or R.bin("==",v998,"tuple")) then
for v1013 in R.iter(R.get(v996,R.num("1"))) do
if true then
local v1014 = v1013

R.call(v921,v1014,v997)
end end
elseif R.bin("==",v998,"maplit") then
for v1015 in R.iter(R.get(v996,R.num("2"))) do
if true then
local v1016 = v1015

R.call(v921,v1016,v997)
end end
for v1017 in R.iter(R.get(v996,R.num("3"))) do
if true then
local v1018 = v1017

R.call(v921,v1018,v997)
end end
elseif R.bin("==",v998,"unary") then
R.call(v921,R.get(v996,R.num("2")),v997)
elseif R.bin("==",v998,"binary") then
R.call(v921,R.get(v996,R.num("2")),v997)
R.call(v921,R.get(v996,R.num("3")),v997)
elseif R.bin("==",v998,"propagate") then
R.call(v921,R.get(v996,R.num("1")),v997)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_expr_locals") end)
v913["collect_expr_locals"] = v921
v922 = R.fn("collect_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v1019 = R.patternArg(A,K,0,"stmts")
local v1020 = R.patternArg(A,K,1,"out")

do
for v1021 in R.iter(v1019) do
if true then
local v1022 = v1021

local v1023 = R.get(v1022,R.num("0"))
if R.bin("==",v1023,"decl") then
R.call(v919,v1020,R.get(v1022,R.num("1")))
R.call(v921,R.get(v1022,R.num("2")),v1020)
elseif R.bin("==",v1023,"decl_typed") then
R.call(v919,v1020,R.get(v1022,R.num("1")))
R.call(v921,R.get(v1022,R.num("3")),v1020)
elseif R.bin("==",v1023,"destructure") then
R.call(v920,R.get(v1022,R.num("1")),v1020)
R.call(v921,R.get(v1022,R.num("2")),v1020)
elseif R.bin("==",v1023,"labeled") then
R.call(v922,R.get(v1022,R.num("2")),v1020)
elseif R.bin("==",v1023,"assign") then
if R.bin("==",R.get(R.get(v1022,R.num("1")),R.num("0")),"var") then
R.call(v919,v1020,R.get(R.get(v1022,R.num("1")),R.num("1")))
end
R.call(v921,R.get(v1022,R.num("2")),v1020)
elseif R.bin("==",v1023,"expr") then
R.call(v921,R.get(v1022,R.num("1")),v1020)
elseif R.bin("==",v1023,"return") then
R.call(v921,R.get(v1022,R.num("1")),v1020)
elseif R.bin("==",v1023,"break_value") then
R.call(v921,R.get(v1022,R.num("1")),v1020)
elseif R.bin("==",v1023,"send") then
R.call(v921,R.get(v1022,R.num("1")),v1020)
R.call(v921,R.get(v1022,R.num("2")),v1020)
elseif R.bin("==",v1023,"go") then
R.call(v921,R.get(v1022,R.num("1")),v1020)
elseif R.bin("==",v1023,"yield") then
R.call(v921,R.get(v1022,R.num("1")),v1020)
elseif R.bin("==",v1023,"select") then
for v1024 in R.iter(R.get(v1022,R.num("1"))) do
if true then
local v1025 = v1024

if R.bin("==",R.get(v1025,R.num("0")),"recv") then
if R.bin("!=",R.get(v1025,R.num("1")),"") then
R.call(v919,v1020,R.get(v1025,R.num("1")))
end
R.call(v921,R.get(v1025,R.num("2")),v1020)
R.call(v922,R.get(v1025,R.num("3")),v1020)
elseif R.bin("==",R.get(v1025,R.num("0")),"send") then
R.call(v921,R.get(v1025,R.num("1")),v1020)
R.call(v921,R.get(v1025,R.num("2")),v1020)
R.call(v922,R.get(v1025,R.num("3")),v1020)
else
R.call(v922,R.get(v1025,R.num("1")),v1020)
end
end end
elseif R.bin("==",v1023,"if") then
for v1026 in R.iter(R.get(v1022,R.num("1"))) do
if true then
local v1027 = v1026

R.call(v921,R.get(v1027,R.num("0")),v1020)
R.call(v922,R.get(v1027,R.num("1")),v1020)
end end
R.call(v922,R.get(v1022,R.num("2")),v1020)
elseif R.bin("==",v1023,"while") then
R.call(v921,R.get(v1022,R.num("1")),v1020)
R.call(v922,R.get(v1022,R.num("2")),v1020)
elseif R.bin("==",v1023,"for") then
R.call(v920,R.get(v1022,R.num("1")),v1020)
R.call(v921,R.get(v1022,R.num("2")),v1020)
R.call(v922,R.get(v1022,R.num("3")),v1020)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_stmt_locals") end)
v913["collect_stmt_locals"] = v922
v923 = R.fn("copy_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v1028 = R.patternArg(A,K,0,"items")

do
local v1029 = R.list()
for v1030 in R.iter(v1028) do
if true then
local v1031 = v1030

R.call(P["push_back"],v1029,v1031)
end end
do return v1029 end

end
return R.None
end end
error("no matching clause for copy_list") end)
v913["copy_list"] = v923
v924 = R.fn("ctx_extra",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","idx"},false,false) then
local v1032 = R.patternArg(A,K,0,"ctx")
local v1033 = R.patternArg(A,K,1,"idx")

do
if R.bin(">",R.call(P["len"],v1032),v1033) then
do return R.get(v1032,v1033) end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ctx_extra") end)
v913["ctx_extra"] = v924
v925 = R.fn("var_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1034 = R.patternArg(A,K,0,"name")

do
if (R.bin(">",R.call(P["len"],v1034),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1034,R.num("1"),R.num("1")),"$")) then
do return R.bin("+","priv_",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1034,R.num("2"),R.call(P["len"],v1034))) end
end
do return v1034 end

end
return R.None
end end
error("no matching clause for var_name") end)
v913["var_name"] = v925
v926 = R.fn("is_private_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1035 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">",R.call(P["len"],v1035),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1035,R.num("1"),R.num("1")),"$")) end

end
return R.None
end end
error("no matching clause for is_private_name") end)
v913["is_private_name"] = v926
v927 = R.fn("lookup_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1036 = R.patternArg(A,K,0,"ctx")
local v1037 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v1036),R.num("10")) then
do return "" end
end
local v1038 = R.get(v1036,R.num("10"))
local v1039 = R.bin("-",R.call(P["len"],v1038),R.num("1"))
while R.bin(">=",v1039,R.num("0")) do
if R.bin("==",R.get(R.get(v1038,v1039),R.num("0")),v1037) then
do return R.get(R.get(v1038,v1039),R.num("1")) end
end
v1039 = R.assign(v1039,R.bin("-",v1039,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for lookup_binding") end)
v913["lookup_binding"] = v927
v928 = R.fn("add_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v1040 = R.patternArg(A,K,0,"ctx")
local v1041 = R.patternArg(A,K,1,"name")
local v1042 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v1040,R.num("10")),R.list(v1041,v1042))
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_binding") end)
v913["add_binding"] = v928
v929 = R.fn("prealloc_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1043 = R.patternArg(A,K,0,"ctx")
local v1044 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v1043),R.num("12")) then
do return "" end
end
for v1045 in R.iter(R.get(v1043,R.num("12"))) do
if true then
local v1046 = v1045

if R.bin("==",R.get(v1046,R.num("0")),v1044) then
do return R.get(v1046,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for prealloc_get") end)
v913["prealloc_get"] = v929
v930 = R.fn("prealloc_add",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v1047 = R.patternArg(A,K,0,"ctx")
local v1048 = R.patternArg(A,K,1,"name")
local v1049 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v1047,R.num("12")),R.list(v1048,v1049))
do return R["None"] end

end
return R.None
end end
error("no matching clause for prealloc_add") end)
v913["prealloc_add"] = v930
v931 = R.fn("fresh_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v1050 = R.patternArg(A,K,0,"ctx")
local v1051 = R.patternArg(A,K,1,"prefix")

do
local v1052 = R.get(v1050,R.num("11"))
local v1053 = R.get(v1052,R.num("0"))
R.set(v1052,R.num("0"),R.bin("+",v1053,R.num("1")))
do return R.bin("+",R.bin("+","_",v1051),R.call(R["str"],v1053)) end

end
return R.None
end end
error("no matching clause for fresh_name") end)
v913["fresh_name"] = v931
v932 = R.fn("child_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","extra"},false,false) then
local v1054 = R.patternArg(A,K,0,"ctx")
local v1055 = R.patternArg(A,K,1,"extra")

do
local v1056 = R.call(v923,R.call(v924,v1054,R.num("5")))
for v1057 in R.iter(v1055) do
if true then
local v1058 = v1057

R.call(v919,v1056,v1058)
end end
local v1059 = R.call(v923,R.call(v924,v1054,R.num("6")))
do return R.list(R.get(v1054,R.num("0")),R.get(v1054,R.num("1")),R.get(v1054,R.num("2")),R.get(v1054,R.num("3")),R.get(v1054,R.num("4")),v1056,v1059,R.call(v923,R.call(v924,v1054,R.num("7"))),R.call(v923,R.call(v924,v1054,R.num("8"))),R.call(v923,R.call(v924,v1054,R.num("9"))),R.call(v923,R.call(v924,v1054,R.num("10"))),R.call(v924,v1054,R.num("11")),R.call(v923,R.call(v924,v1054,R.num("12")))) end

end
return R.None
end end
error("no matching clause for child_ctx") end)
v913["child_ctx"] = v932
v933 = R.fn("child_label_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v1060 = R.patternArg(A,K,0,"ctx")
local v1061 = R.patternArg(A,K,1,"label")

do
local v1062 = R.call(v923,R.call(v924,v1060,R.num("6")))
R.call(P["push_back"],v1062,v1061)
local v1063 = R.call(v923,R.call(v924,v1060,R.num("5")))
do return R.list(R.get(v1060,R.num("0")),R.get(v1060,R.num("1")),R.get(v1060,R.num("2")),R.get(v1060,R.num("3")),R.get(v1060,R.num("4")),v1063,v1062,R.call(v923,R.call(v924,v1060,R.num("7"))),R.call(v923,R.call(v924,v1060,R.num("8"))),R.call(v923,R.call(v924,v1060,R.num("9"))),R.call(v923,R.call(v924,v1060,R.num("10"))),R.call(v924,v1060,R.num("11")),R.call(v923,R.call(v924,v1060,R.num("12")))) end

end
return R.None
end end
error("no matching clause for child_label_ctx") end)
v913["child_label_ctx"] = v933
v934 = R.fn("label_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v1064 = R.patternArg(A,K,0,"ctx")
local v1065 = R.patternArg(A,K,1,"label")

do
if R.bin("<=",R.call(P["len"],v1064),R.num("6")) then
do return false end
end
for v1066 in R.iter(R.get(v1064,R.num("6"))) do
if true then
local v1067 = v1066

if R.bin("==",v1067,v1065) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_present") end)
v913["label_present"] = v934
v935 = R.fn("alias_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v1068 = R.patternArg(A,K,0,"name")
local v1069 = R.patternArg(A,K,1,"ctx")

do
for v1070 in R.iter(R.get(v1069,R.num("4"))) do
if true then
local v1071 = v1070

if R.bin("==",R.get(v1071,R.num("0")),v1068) then
do return R.get(v1071,R.num("1")) end
end
end end
for v1072 in R.iter(R.get(v1069,R.num("1"))) do
if true then
local v1073 = v1072

if R.bin("==",R.get(v1073,R.num("0")),v1068) then
do return R.get(v1073,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for alias_target") end)
v913["alias_target"] = v935
v936 = R.fn("module_field_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","field","ctx"},false,false) then
local v1074 = R.patternArg(A,K,0,"root")
local v1075 = R.patternArg(A,K,1,"field")
local v1076 = R.patternArg(A,K,2,"ctx")

do
for v1077 in R.iter(R.get(v1076,R.num("2"))) do
if true then
local v1078 = v1077

if R.bin("==",R.get(v1078,R.num("0")),v1074) then
if R.call(v915,R.get(v1078,R.num("1")),v1075) then
do return R.bin("+",R.bin("+",R.bin("+","simp_",v1074),"__"),v1075) end
end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for module_field_target") end)
v913["module_field_target"] = v936
v937 = R.fn("lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1079 = R.patternArg(A,K,0,"s")

do
local v1080 = R.list()
R.call(P["push_back"],v1080,"\"")
local v1081 = R.num("1")
local v1082 = R.call(P["len"],v1079)
while R.bin("<=",v1081,v1082) do
local v1083 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1079,v1081)
if R.bin("==",v1083,R.num("34")) then
R.call(P["push_back"],v1080,"\\\"")
elseif R.bin("==",v1083,R.num("92")) then
R.call(P["push_back"],v1080,"\\\\")
elseif R.bin("==",v1083,R.num("10")) then
R.call(P["push_back"],v1080,"\\n")
elseif R.bin("==",v1083,R.num("13")) then
R.call(P["push_back"],v1080,"\\r")
elseif R.bin("==",v1083,R.num("9")) then
R.call(P["push_back"],v1080,"\\t")
else
R.call(P["push_back"],v1080,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1079,v1081,v1081))
end
v1081 = R.assign(v1081,R.bin("+",v1081,R.num("1")))
end
R.call(P["push_back"],v1080,"\"")
do return R.call(P["join"],v1080,"") end

end
return R.None
end end
error("no matching clause for lua_quote") end)
v913["lua_quote"] = v937
v938 = R.fn("trim_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1084 = R.patternArg(A,K,0,"s")

do
local v1085 = R.num("1")
local v1086 = R.call(P["len"],v1084)
while (R.bin("<=",v1085,v1086) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1084,v1085),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1084,v1085),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1084,v1085),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1084,v1085),R.num("13")))) do
v1085 = R.assign(v1085,R.bin("+",v1085,R.num("1")))
end
while (R.bin(">=",v1086,v1085) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1084,v1086),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1084,v1086),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1084,v1086),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1084,v1086),R.num("13")))) do
v1086 = R.assign(v1086,R.bin("-",v1086,R.num("1")))
end
if R.bin("<",v1086,v1085) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1084,v1085,v1086) end

end
return R.None
end end
error("no matching clause for trim_text") end)
v913["trim_text"] = v938
v939 = R.fn("interpolation_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","open_at","last"},false,false) then
local v1087 = R.patternArg(A,K,0,"raw")
local v1088 = R.patternArg(A,K,1,"open_at")
local v1089 = R.patternArg(A,K,2,"last")

do
local v1090 = R.num("1")
local v1091 = R.bin("+",v1088,R.num("1"))
local v1092 = R.num("0")
while R.bin("<=",v1091,v1089) do
local v1093 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1087,v1091)
if R.bin("!=",v1092,R.num("0")) then
if R.bin("==",v1093,R.num("92")) then
v1091 = R.assign(v1091,R.bin("+",v1091,R.num("2")))
elseif R.bin("==",v1093,v1092) then
v1092 = R.assign(v1092,R.num("0"))
v1091 = R.assign(v1091,R.bin("+",v1091,R.num("1")))
else
v1091 = R.assign(v1091,R.bin("+",v1091,R.num("1")))
end
elseif (R.bin("==",v1093,R.num("34")) or R.bin("==",v1093,R.num("96"))) then
v1092 = R.assign(v1092,v1093)
v1091 = R.assign(v1091,R.bin("+",v1091,R.num("1")))
elseif R.bin("==",v1093,R.num("123")) then
v1090 = R.assign(v1090,R.bin("+",v1090,R.num("1")))
v1091 = R.assign(v1091,R.bin("+",v1091,R.num("1")))
elseif R.bin("==",v1093,R.num("125")) then
v1090 = R.assign(v1090,R.bin("-",v1090,R.num("1")))
if R.bin("==",v1090,R.num("0")) then
do return v1091 end
end
v1091 = R.assign(v1091,R.bin("+",v1091,R.num("1")))
else
v1091 = R.assign(v1091,R.bin("+",v1091,R.num("1")))
end
end
R.call(v295["fail"],"unterminated string interpolation")
do return v1089 end

end
return R.None
end end
error("no matching clause for interpolation_end") end)
v913["interpolation_end"] = v939
v940 = R.fn("normalize_triple_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v1094 = R.patternArg(A,K,0,"body")

do
local v1095 = false
local v1096 = R.num("1")
local v1097 = R.call(P["len"],v1094)
while R.bin("<=",v1096,v1097) do
local v1098 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1094,v1096)
if (R.bin("==",v1098,R.num("10")) or R.bin("==",v1098,R.num("13"))) then
v1095 = R.assign(v1095,true)
end
v1096 = R.assign(v1096,R.bin("+",v1096,R.num("1")))
end
local v1099 = R.list()
local v1100 = R.num("1")
local v1101 = R.num("1")
while true do
local v1102 = v1100
while (R.bin("<=",v1102,v1097) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1094,v1102),R.num("10"))) do
v1102 = R.assign(v1102,R.bin("+",v1102,R.num("1")))
end
local v1103 = R.bin("-",v1102,R.num("1"))
if (R.bin(">=",v1103,v1100) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1094,v1103),R.num("13"))) then
v1103 = R.assign(v1103,R.bin("-",v1103,R.num("1")))
end
local v1104 = v1100
if v1095 then
local v1105 = v1100
while (R.bin("<=",v1105,v1103) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1094,v1105),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1094,v1105),R.num("9")))) do
v1105 = R.assign(v1105,R.bin("+",v1105,R.num("1")))
end
if (R.bin("<=",v1105,v1103) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1094,v1105),R.num("124"))) then
v1104 = R.assign(v1104,R.bin("+",v1105,R.num("1")))
end
end
R.call(P["push_back"],v1099,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1094,v1104,v1103))
if R.bin(">",v1102,v1097) then
break
end
R.call(P["push_back"],v1099,"\n")
v1100 = R.assign(v1100,R.bin("+",v1102,R.num("1")))
end
do return R.call(P["join"],v1099,"") end

end
return R.None
end end
error("no matching clause for normalize_triple_content") end)
v913["normalize_triple_content"] = v940
v941 = R.fn("cg_string_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"content","ctx"},false,false) then
local v1106 = R.patternArg(A,K,0,"content")
local v1107 = R.patternArg(A,K,1,"ctx")

do
local v1108 = R.call(P["len"],v1106)
local v1109 = R.list()
local v1110 = R.list()
local v1111 = R.num("1")
while R.bin("<=",v1111,v1108) do
local v1112 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1106,v1111)
if R.bin("==",v1112,R.num("92")) then
if R.bin(">",R.bin("+",v1111,R.num("1")),v1108) then
R.call(v295["fail"],"unterminated string escape")
end
local v1113 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1106,R.bin("+",v1111,R.num("1")))
if R.bin("==",v1113,R.num("110")) then
R.call(P["push_back"],v1110,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("10")))
elseif R.bin("==",v1113,R.num("116")) then
R.call(P["push_back"],v1110,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("9")))
elseif R.bin("==",v1113,R.num("114")) then
R.call(P["push_back"],v1110,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("13")))
elseif ((((((R.bin("==",v1113,R.num("92")) or R.bin("==",v1113,R.num("34"))) or R.bin("==",v1113,R.num("39"))) or R.bin("==",v1113,R.num("123"))) or R.bin("==",v1113,R.num("125"))) or R.bin("==",v1113,R.num("36"))) or R.bin("==",v1113,R.num("35"))) then
R.call(P["push_back"],v1110,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v1113))
else
R.call(v295["fail"],R.bin("+","invalid string escape near ",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1106,v1111,R.bin("+",v1111,R.num("1")))))
end
v1111 = R.assign(v1111,R.bin("+",v1111,R.num("2")))
elseif (R.bin("==",v1112,R.num("123")) or (((R.bin("==",v1112,R.num("36")) or R.bin("==",v1112,R.num("35"))) and R.bin("<=",R.bin("+",v1111,R.num("1")),v1108)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1106,R.bin("+",v1111,R.num("1"))),R.num("123")))) then
local v1114 = v1111
if (R.bin("==",v1112,R.num("36")) or R.bin("==",v1112,R.num("35"))) then
v1114 = R.assign(v1114,R.bin("+",v1111,R.num("1")))
end
if R.bin(">",R.call(P["len"],v1110),R.num("0")) then
R.call(P["push_back"],v1109,R.call(v937,R.call(P["join"],v1110,"")))
v1110 = R.assign(v1110,R.list())
end
local v1115 = R.call(v939,v1106,v1114,v1108)
local v1116 = R.call(v938,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1106,R.bin("+",v1114,R.num("1")),R.bin("-",v1115,R.num("1"))))
if R.bin("==",v1116,"") then
R.call(v295["fail"],"empty string interpolation")
end
local v1117 = R.call(v643["lex"],v1116)
local v1118 = R.list(v1117,R.num("0"),false,R.list())
local v1119 = R.call(v295["parse_expr"],v1118)
R.call(P["push_back"],v1109,R.bin("+",R.bin("+","R.str(",R.call(v947,v1119,v1107)),")"))
v1111 = R.assign(v1111,R.bin("+",v1115,R.num("1")))
else
R.call(P["push_back"],v1110,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1106,v1111,v1111))
v1111 = R.assign(v1111,R.bin("+",v1111,R.num("1")))
end
end
if R.bin(">",R.call(P["len"],v1110),R.num("0")) then
R.call(P["push_back"],v1109,R.call(v937,R.call(P["join"],v1110,"")))
end
if R.bin("==",R.call(P["len"],v1109),R.num("0")) then
do return "\"\"" end
end
if R.bin("==",R.call(P["len"],v1109),R.num("1")) then
do return R.get(v1109,R.num("0")) end
end
do return R.bin("+",R.bin("+","(",R.call(P["join"],v1109," .. ")),")") end

end
return R.None
end end
error("no matching clause for cg_string_content") end)
v913["cg_string_content"] = v941
v942 = R.fn("cg_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","ctx"},false,false) then
local v1120 = R.patternArg(A,K,0,"raw")
local v1121 = R.patternArg(A,K,1,"ctx")

do
if (R.bin(">=",R.call(P["len"],v1120),R.num("6")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1120,R.num("1"),R.num("3")),"\"\"\"")) then
local v1122 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1120,R.num("4"),R.bin("-",R.call(P["len"],v1120),R.num("3")))
do return R.call(v941,R.call(v940,v1122),v1121) end
end
do return R.call(v941,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1120,R.num("2"),R.bin("-",R.call(P["len"],v1120),R.num("1"))),v1121) end

end
return R.None
end end
error("no matching clause for cg_string") end)
v913["cg_string"] = v942
v943 = R.fn("spaces",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"level"},false,false) then
local v1123 = R.patternArg(A,K,0,"level")

do
local v1124 = R.list()
local v1125 = R.num("0")
while R.bin("<",v1125,v1123) do
R.call(P["push_back"],v1124,"    ")
v1125 = R.assign(v1125,R.bin("+",v1125,R.num("1")))
end
do return R.call(P["join"],v1124,"") end

end
return R.None
end end
error("no matching clause for spaces") end)
v913["spaces"] = v943
v944 = R.fn("cg_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","body","level","ctx"},false,false) then
local v1126 = R.patternArg(A,K,0,"lines")
local v1127 = R.patternArg(A,K,1,"body")
local v1128 = R.patternArg(A,K,2,"level")
local v1129 = R.patternArg(A,K,3,"ctx")

do
local v1130 = R.num("0")
while R.bin("<",v1130,R.call(P["len"],v1127)) do
local v1131 = R.get(v1127,v1130)
if (R.bin("==",v1130,R.bin("-",R.call(P["len"],v1127),R.num("1"))) and R.bin("==",R.get(v1131,R.num("0")),"expr")) then
R.call(P["push_back"],v1126,R.bin("+",R.bin("+",R.bin("+",R.call(v943,v1128),"do return "),R.call(v947,R.get(v1131,R.num("1")),v1129))," end"))
else
R.call(v952,v1126,v1131,v1128,v1129)
end
v1130 = R.assign(v1130,R.bin("+",v1130,R.num("1")))
end
R.call(P["push_back"],v1126,R.bin("+",R.call(v943,v1128),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_closure_body") end)
v913["cg_closure_body"] = v944
v945 = R.fn("cg_closure",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1132 = R.patternArg(A,K,0,"node")
local v1133 = R.patternArg(A,K,1,"ctx")

do
local v1134 = R.get(v1132,R.num("1"))
local v1135 = R.get(v1132,R.num("2"))
local v1136 = R.list()
local v1137 = R.list()
if R.bin(">",R.call(P["len"],v1132),R.num("3")) then
v1136 = R.assign(v1136,R.get(v1132,R.num("3")))
end
if R.bin(">",R.call(P["len"],v1132),R.num("4")) then
v1137 = R.assign(v1137,R.get(v1132,R.num("4")))
end
local v1138 = R.list()
for v1139 in R.iter(v1134) do
if true then
local v1140 = v1139

R.call(v920,v1140,v1138)
end end
if R.bin(">",R.call(P["len"],v1136),R.num("0")) then
R.call(v920,v1136,v1138)
end
if R.bin(">",R.call(P["len"],v1137),R.num("0")) then
R.call(v920,v1137,v1138)
end
R.call(v922,v1135,v1138)
local v1141 = R.call(v932,v1133,v1138)
R.set(v1141,R.num("7"),R.list())
R.set(v1141,R.num("8"),R.list())
local v1142 = R.list()
for v1143 in R.iter(v1134) do
if true then
local v1144 = v1143

R.call(P["push_back"],v1142,R.call(v959,v1144))
end end
local v1145 = R.bin("+",R.bin("+","{",R.call(P["join"],v1142,", ")),"}")
local v1146 = R.list()
local v1147 = R.list()
local v1148 = R.list()
local v1149 = R.num("0")
while R.bin("<",v1149,R.call(P["len"],v1134)) do
local v1150 = R.call(v959,R.get(v1134,v1149))
local v1151 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1149)),", "),v1150),")")
local v1152 = R.call(v960,R.get(v1134,v1149),v1151,v1148,v1141)
if R.bin("!=",R.get(v1152,R.num("0")),"true") then
R.call(P["push_back"],v1146,R.get(v1152,R.num("0")))
end
for v1153 in R.iter(R.get(v1152,R.num("1"))) do
if true then
local v1154 = v1153

R.call(P["push_back"],v1147,v1154)
end end
v1149 = R.assign(v1149,R.bin("+",v1149,R.num("1")))
end
local v1155 = "false"
if R.bin(">",R.call(P["len"],v1136),R.num("0")) then
v1155 = R.assign(v1155,"true")
end
local v1156 = "false"
if R.bin(">",R.call(P["len"],v1137),R.num("0")) then
v1156 = R.assign(v1156,"true")
end
if R.bin(">",R.call(P["len"],v1136),R.num("0")) then
local v1157 = R.call(v960,v1136,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1134))),")"),v1148,v1141)
if R.bin("!=",R.get(v1157,R.num("0")),"true") then
R.call(P["push_back"],v1146,R.get(v1157,R.num("0")))
end
for v1158 in R.iter(R.get(v1157,R.num("1"))) do
if true then
local v1159 = v1158

R.call(P["push_back"],v1147,v1159)
end end
end
if R.bin(">",R.call(P["len"],v1137),R.num("0")) then
local v1160 = R.call(v960,v1137,R.bin("+",R.bin("+","R.patternKeys(K,",v1145),")"),v1148,v1141)
if R.bin("!=",R.get(v1160,R.num("0")),"true") then
R.call(P["push_back"],v1146,R.get(v1160,R.num("0")))
end
for v1161 in R.iter(R.get(v1160,R.num("1"))) do
if true then
local v1162 = v1161

R.call(P["push_back"],v1147,v1162)
end end
end
local v1163 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1145),","),v1155),","),v1156),")")
if R.bin(">",R.call(P["len"],v1146),R.num("0")) then
v1163 = R.assign(v1163,R.bin("+",R.bin("+",v1163," and "),R.call(P["join"],v1146," and ")))
end
local v1164 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v937,"<closure>")),",function(...) local A,K=R.args(...)"))
R.call(P["push_back"],v1164,"    local G={}")
R.call(P["push_back"],v1164,R.bin("+",R.bin("+","    if ",v1163)," then"))
for v1165 in R.iter(v1147) do
if true then
local v1166 = v1165

R.call(P["push_back"],v1164,R.bin("+","        ",v1166))
end end
R.call(v944,v1164,v1135,R.num("3"),v1141)
R.call(P["push_back"],v1164,"    end")
R.call(P["push_back"],v1164,R.bin("+",R.bin("+","    error(",R.call(v937,"no matching clause for <closure>")),")"))
R.call(P["push_back"],v1164,"end)")
do return R.call(P["join"],v1164,"\n") end

end
return R.None
end end
error("no matching clause for cg_closure") end)
v913["cg_closure"] = v945
v946 = R.fn("cg_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args","ctx"},false,false) then
local v1167 = R.patternArg(A,K,0,"args")
local v1168 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1167),R.num("0")) then
do return "" end
end
local v1169 = R.list()
for v1170 in R.iter(v1167) do
if true then
local v1171 = v1170

local v1172 = R.get(v1171,R.num("0"))
if R.bin("==",v1172,"spread") then
R.call(P["push_back"],v1169,R.bin("+",R.bin("+","R.spread(",R.call(v947,R.get(v1171,R.num("1")),v1168)),")"))
elseif R.bin("==",v1172,"kwspread") then
R.call(P["push_back"],v1169,R.bin("+",R.bin("+","R.kw(",R.call(v947,R.get(v1171,R.num("1")),v1168)),")"))
elseif R.bin("==",v1172,"named") then
R.call(P["push_back"],v1169,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.named(",R.call(v937,R.get(v1171,R.num("1")))),", "),R.call(v947,R.get(v1171,R.num("2")),v1168)),")"))
else
R.call(P["push_back"],v1169,R.call(v947,v1171,v1168))
end
end end
do return R.bin("+",", ",R.call(P["join"],v1169,", ")) end

end
return R.None
end end
error("no matching clause for cg_args") end)
v913["cg_args"] = v946
v947 = R.fn("cg_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1173 = R.patternArg(A,K,0,"node")
local v1174 = R.patternArg(A,K,1,"ctx")

do
local v1175 = R.get(v1173,R.num("0"))
if R.bin("==",v1175,"num") then
do return R.bin("+",R.bin("+","R.num(",R.call(v937,R.get(v1173,R.num("1")))),")") end
end
if R.bin("==",v1175,"str") then
local v1176 = R.get(v1173,R.num("1"))
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1176,R.num("1"),R.num("1")),"`") then
local v1177 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1176,R.num("2"),R.bin("-",R.call(P["len"],v1176),R.num("1")))
do return R.call(v937,v1177) end
end
do return R.call(v942,v1176,v1174) end
end
if R.bin("==",v1175,"bool") then
do return R.get(v1173,R.num("1")) end
end
if R.bin("==",v1175,"none") then
do return "R.None" end
end
if R.bin("==",v1175,"atom") then
do return R.bin("+",R.bin("+","R.atom(",R.call(v937,R.get(v1173,R.num("1")))),")") end
end
if R.bin("==",v1175,"var") then
local v1178 = R.get(v1173,R.num("1"))
if (R.bin(">",R.call(P["len"],v1174),R.num("5")) and R.call(v915,R.get(v1174,R.num("5")),v1178)) then
do return R.bin("+","v_",R.call(v925,v1178)) end
end
local v1179 = R.call(v927,v1174,v1178)
if R.bin("!=",v1179,"") then
do return v1179 end
end
local v1180 = R.call(v935,v1178,v1174)
if R.bin("!=",v1180,"") then
do return v1180 end
end
if R.call(v918,v1178,v1174) then
do return R.bin("+","simp_",v1178) end
end
if R.call(v916,v1178) then
do return R.call(v917,v1178) end
end
do return R.bin("+","v_",R.call(v925,v1178)) end
end
if R.bin("==",v1175,"list") then
local v1181 = R.get(v1173,R.num("1"))
local v1182 = R.list()
for v1183 in R.iter(v1181) do
if true then
local v1184 = v1183

R.call(P["push_back"],v1182,R.call(v947,v1184,v1174))
end end
do return R.bin("+",R.bin("+","R.list(",R.call(P["join"],v1182,", ")),")") end
end
if R.bin("==",v1175,"tuple") then
local v1185 = R.get(v1173,R.num("1"))
local v1186 = R.list()
for v1187 in R.iter(v1185) do
if true then
local v1188 = v1187

R.call(P["push_back"],v1186,R.call(v947,v1188,v1174))
end end
do return R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1186,", ")),")") end
end
if R.bin("==",v1175,"propagate") then
do return R.bin("+",R.bin("+","R.propagate(",R.call(v947,R.get(v1173,R.num("1")),v1174)),")") end
end
if R.bin("==",v1175,"receive") then
do return R.bin("+",R.bin("+","(function(v) if v==nil then return R.None end return v end)(R.recv(",R.call(v947,R.get(v1173,R.num("1")),v1174)),"))") end
end
if R.bin("==",v1175,"decorate") then
local v1189 = R.call(v947,R.get(v1173,R.num("2")),v1174)
local v1190 = R.get(v1173,R.num("1"))
local v1191 = R.bin("-",R.call(P["len"],v1190),R.num("1"))
while R.bin(">=",v1191,R.num("0")) do
v1189 = R.assign(v1189,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v947,R.get(v1190,v1191),v1174)),", "),v1189),")"))
v1191 = R.assign(v1191,R.bin("-",v1191,R.num("1")))
end
do return v1189 end
end
if R.bin("==",v1175,"field") then
local v1192 = R.get(v1173,R.num("1"))
if (R.bin("==",R.get(v1192,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1174),R.num("5")) and R.call(v915,R.get(v1174,R.num("5")),R.get(v1192,R.num("1")))))) then
local v1193 = R.call(v936,R.get(v1192,R.num("1")),R.get(v1173,R.num("2")),v1174)
if R.bin("!=",v1193,"") then
do return v1193 end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",R.call(v947,R.get(v1173,R.num("1")),v1174)),", "),R.call(v937,R.get(v1173,R.num("2")))),")") end
end
if R.bin("==",v1175,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v947,R.get(v1173,R.num("1")),v1174)),", "),R.call(v947,R.get(v1173,R.num("2")),v1174)),")") end
end
if R.bin("==",v1175,"call") then
local v1194 = R.get(v1173,R.num("1"))
if R.bin("==",R.get(v1194,R.num("0")),"field") then
local v1195 = R.get(v1194,R.num("1"))
local v1196 = R.get(v1194,R.num("2"))
if (R.bin("==",R.get(v1195,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1174),R.num("5")) and R.call(v915,R.get(v1174,R.num("5")),R.get(v1195,R.num("1")))))) then
local v1197 = R.call(v936,R.get(v1195,R.num("1")),v1196,v1174)
if R.bin("!=",v1197,"") then
do return R.bin("+",R.bin("+",R.bin("+","R.call(",v1197),R.call(v946,R.get(v1173,R.num("2")),v1174)),")") end
end
end
local v1198 = R.bin("+","v_",R.call(v925,v1196))
if (R.bin(">",R.call(P["len"],v1174),R.num("5")) and R.call(v915,R.get(v1174,R.num("5")),v1196)) then
v1198 = R.assign(v1198,R.bin("+","v_",R.call(v925,v1196)))
else
local v1199 = R.call(v927,v1174,v1196)
if R.bin("!=",v1199,"") then
v1198 = R.assign(v1198,v1199)
else
local v1200 = R.call(v935,v1196,v1174)
if R.bin("!=",v1200,"") then
v1198 = R.assign(v1198,v1200)
elseif R.call(v918,v1196,v1174) then
v1198 = R.assign(v1198,R.bin("+","simp_",v1196))
elseif R.call(v916,v1196) then
v1198 = R.assign(v1198,R.call(v917,v1196))
end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.dot(",R.call(v947,v1195,v1174)),", "),R.call(v937,v1196)),", "),v1198),R.call(v946,R.get(v1173,R.num("2")),v1174)),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v947,v1194,v1174)),R.call(v946,R.get(v1173,R.num("2")),v1174)),")") end
end
if R.bin("==",v1175,"closure") then
do return R.call(v945,v1173,v1174) end
end
if R.bin("==",v1175,"maplit") then
local v1201 = R.get(v1173,R.num("1"))
local v1202 = R.get(v1173,R.num("2"))
local v1203 = R.get(v1173,R.num("3"))
local v1204 = R.list()
local v1205 = R.num("0")
while R.bin("<",v1205,R.call(P["len"],v1202)) do
R.call(P["push_back"],v1204,R.call(v947,R.get(v1202,v1205),v1174))
R.call(P["push_back"],v1204,R.call(v947,R.get(v1203,v1205),v1174))
v1205 = R.assign(v1205,R.bin("+",v1205,R.num("1")))
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.map(",R.call(v937,v1201)),",{"),R.call(P["join"],v1204,",")),"})") end
end
if R.bin("==",v1175,"ifexpr") then
do return R.call(v954,v1173,v1174) end
end
if R.bin("==",v1175,"matchexpr") then
do return R.call(v955,v1173,v1174) end
end
if R.bin("==",v1175,"loopexpr") then
do return R.call(v956,v1173,v1174) end
end
if R.bin("==",v1175,"unary") then
local v1206 = R.get(v1173,R.num("1"))
local v1207 = R.call(v947,R.get(v1173,R.num("2")),v1174)
if (R.bin("==",v1206,"not") or R.bin("==",v1206,"!")) then
do return R.bin("+",R.bin("+","(not ",v1207),")") end
end
if R.bin("==",v1206,"-") then
do return R.bin("+",R.bin("+","R.neg(",v1207),")") end
end
do return v1207 end
end
if R.bin("==",v1175,"binary") then
local v1208 = R.get(v1173,R.num("1"))
local v1209 = R.call(v947,R.get(v1173,R.num("2")),v1174)
local v1210 = R.call(v947,R.get(v1173,R.num("3")),v1174)
if (R.bin("==",v1208,"and") or R.bin("==",v1208,"&&")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1209)," and "),v1210),")") end
end
if (R.bin("==",v1208,"or") or R.bin("==",v1208,"||")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1209)," or "),v1210),")") end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.bin(",R.call(v937,v1208)),", "),v1209),", "),v1210),")") end
end
do return "R.None" end

end
return R.None
end end
error("no matching clause for cg_expr") end)
v913["cg_expr"] = v947
v948 = R.fn("cg_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1211 = R.patternArg(A,K,0,"lines")
local v1212 = R.patternArg(A,K,1,"stmts")
local v1213 = R.patternArg(A,K,2,"level")
local v1214 = R.patternArg(A,K,3,"ctx")

do
for v1215 in R.iter(v1212) do
if true then
local v1216 = v1215

R.call(v952,v1211,v1216,v1213,v1214)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_body") end)
v913["cg_body"] = v948
v949 = R.fn("cg_go_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1217 = R.patternArg(A,K,0,"lines")
local v1218 = R.patternArg(A,K,1,"node")
local v1219 = R.patternArg(A,K,2,"level")
local v1220 = R.patternArg(A,K,3,"ctx")

do
local v1221 = R.call(v943,v1219)
if R.bin("==",R.get(v1218,R.num("0")),"call") then
local v1222 = R.get(v1218,R.num("1"))
local v1223 = R.get(v1218,R.num("2"))
if R.bin("==",R.get(v1222,R.num("0")),"field") then
local v1224 = R.get(v1222,R.num("1"))
local v1225 = R.get(v1222,R.num("2"))
local v1226 = R.bin("+","v_",R.call(v925,v1225))
if (R.bin(">",R.call(P["len"],v1220),R.num("5")) and R.call(v915,R.get(v1220,R.num("5")),v1225)) then
v1226 = R.assign(v1226,R.bin("+","v_",R.call(v925,v1225)))
else
local v1227 = R.call(v927,v1220,v1225)
if R.bin("!=",v1227,"") then
v1226 = R.assign(v1226,v1227)
else
local v1228 = R.call(v935,v1225,v1220)
if R.bin("!=",v1228,"") then
v1226 = R.assign(v1226,v1228)
elseif R.call(v918,v1225,v1220) then
v1226 = R.assign(v1226,R.bin("+","simp_",v1225))
elseif R.call(v916,v1225) then
v1226 = R.assign(v1226,R.call(v917,v1225))
end
end
end
R.call(P["push_back"],v1217,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1221,"R.spawn(R.dot, "),R.call(v947,v1224,v1220)),", "),R.call(v937,v1225)),", "),v1226),R.call(v946,v1223,v1220)),")"))
else
R.call(P["push_back"],v1217,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1221,"R.spawn(R.call, "),R.call(v947,v1222,v1220)),R.call(v946,v1223,v1220)),")"))
end
else
R.call(P["push_back"],v1217,R.bin("+",R.bin("+",R.bin("+",v1221,"R.spawn(R.call, "),R.call(v947,v1218,v1220)),")"))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_go_stmt") end)
v913["cg_go_stmt"] = v949
v950 = R.fn("cg_select",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1229 = R.patternArg(A,K,0,"lines")
local v1230 = R.patternArg(A,K,1,"node")
local v1231 = R.patternArg(A,K,2,"level")
local v1232 = R.patternArg(A,K,3,"ctx")

do
local v1233 = R.call(v943,v1231)
local v1234 = R.call(v943,R.bin("+",v1231,R.num("1")))
local v1235 = R.get(v1230,R.num("1"))
R.call(P["push_back"],v1229,R.bin("+",v1233,"do"))
R.call(P["push_back"],v1229,R.bin("+",v1234,"local _cases = {}"))
local v1236 = R.num("1")
local v1237 = false
local v1238 = R.list()
for v1239 in R.iter(v1235) do
if true then
local v1240 = v1239

if R.bin("==",R.get(v1240,R.num("0")),"default") then
v1237 = R.assign(v1237,true)
v1238 = R.assign(v1238,R.get(v1240,R.num("1")))
else
if R.bin("==",R.get(v1240,R.num("0")),"recv") then
R.call(P["push_back"],v1229,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1234,"_cases["),R.call(R["str"],v1236)),"] = {\"recv\", "),R.call(v947,R.get(v1240,R.num("2")),v1232)),"}"))
else
R.call(P["push_back"],v1229,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1234,"_cases["),R.call(R["str"],v1236)),"] = {\"send\", "),R.call(v947,R.get(v1240,R.num("1")),v1232)),", "),R.call(v947,R.get(v1240,R.num("2")),v1232)),"}"))
end
v1236 = R.assign(v1236,R.bin("+",v1236,R.num("1")))
end
end end
local v1241 = "false"
if v1237 then
v1241 = R.assign(v1241,"true")
end
R.call(P["push_back"],v1229,R.bin("+",R.bin("+",R.bin("+",v1234,"local _idx, _val = R.select(_cases, "),v1241),")"))
local v1242 = true
local v1243 = R.num("1")
for v1244 in R.iter(v1235) do
if true then
local v1245 = v1244

if R.bin("!=",R.get(v1245,R.num("0")),"default") then
if v1242 then
R.call(P["push_back"],v1229,R.bin("+",R.bin("+",R.bin("+",v1234,"if _idx == "),R.call(R["str"],v1243))," then"))
v1242 = R.assign(v1242,false)
else
R.call(P["push_back"],v1229,R.bin("+",R.bin("+",R.bin("+",v1234,"elseif _idx == "),R.call(R["str"],v1243))," then"))
end
if (R.bin("==",R.get(v1245,R.num("0")),"recv") and R.bin("!=",R.get(v1245,R.num("1")),"")) then
R.call(P["push_back"],v1229,R.bin("+",R.bin("+",R.bin("+",R.call(v943,R.bin("+",v1231,R.num("2"))),"local v_"),R.call(v925,R.get(v1245,R.num("1"))))," = (function(v) if v==nil then return R.None end return v end)(_val)"))
end
R.call(v948,v1229,R.get(v1245,R.num("3")),R.bin("+",v1231,R.num("2")),v1232)
v1243 = R.assign(v1243,R.bin("+",v1243,R.num("1")))
end
end end
if v1237 then
if v1242 then
R.call(v948,v1229,v1238,R.bin("+",v1231,R.num("1")),v1232)
else
R.call(P["push_back"],v1229,R.bin("+",v1234,"else"))
R.call(v948,v1229,v1238,R.bin("+",v1231,R.num("2")),v1232)
end
end
if (not v1242) then
R.call(P["push_back"],v1229,R.bin("+",v1234,"end"))
end
R.call(P["push_back"],v1229,R.bin("+",v1233,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_select") end)
v913["cg_select"] = v950
v951 = R.fn("cg_target_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1246 = R.patternArg(A,K,0,"node")
local v1247 = R.patternArg(A,K,1,"ctx")

do
local v1248 = R.get(v1246,R.num("0"))
if R.bin("==",v1248,"var") then
do return R.call(v947,v1246,v1247) end
end
if R.bin("==",v1248,"field") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v951,R.get(v1246,R.num("1")),v1247)),", R.atom("),R.call(v937,R.get(v1246,R.num("2")))),"))") end
end
if R.bin("==",v1248,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v951,R.get(v1246,R.num("1")),v1247)),", "),R.call(v947,R.get(v1246,R.num("2")),v1247)),")") end
end
R.call(v295["fail"],"unsupported assignment target")
do return "nil" end

end
return R.None
end end
error("no matching clause for cg_target_get") end)
v913["cg_target_get"] = v951
v952 = R.fn("cg_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1249 = R.patternArg(A,K,0,"lines")
local v1250 = R.patternArg(A,K,1,"node")
local v1251 = R.patternArg(A,K,2,"level")
local v1252 = R.patternArg(A,K,3,"ctx")

do
local v1253 = R.call(v943,v1251)
local v1254 = R.get(v1250,R.num("0"))
if R.bin("==",v1254,"decl") then
if R.bin("==",v1251,R.num("0")) then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1253,"v_"),R.call(v925,R.get(v1250,R.num("1"))))," = "),R.call(v947,R.get(v1250,R.num("2")),v1252)))
else
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1253,"local v_"),R.call(v925,R.get(v1250,R.num("1"))))," = "),R.call(v947,R.get(v1250,R.num("2")),v1252)))
end
elseif R.bin("==",v1254,"decl_typed") then
local v1255 = R.call(v779["type_encode"],R.get(v1250,R.num("2")),R.call(v924,v1252,R.num("9")),R.call(v924,v1252,R.num("7")))
local v1256 = R.call(v779["type_display"],R.get(v1250,R.num("2")),R.call(v924,v1252,R.num("9")),R.call(v924,v1252,R.num("7")))
local v1257 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",R.call(v947,R.get(v1250,R.num("3")),v1252)),","),R.call(v937,v1255)),",nil,"),R.call(v937,v1256)),")")
if R.bin("==",v1251,R.num("0")) then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1253,"v_"),R.call(v925,R.get(v1250,R.num("1"))))," = "),v1257))
else
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1253,"local v_"),R.call(v925,R.get(v1250,R.num("1"))))," = "),v1257))
end
elseif R.bin("==",v1254,"destructure") then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",v1253,"local _destructure = "),R.call(v947,R.get(v1250,R.num("2")),v1252)))
local v1258 = R.list()
local v1259 = R.call(v960,R.get(v1250,R.num("1")),"_destructure",v1258,v1252)
if R.bin("!=",R.get(v1259,R.num("0")),"true") then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1253,"if not ("),R.get(v1259,R.num("0"))),") then error("),R.call(v937,"pattern match failed")),") end"))
end
for v1260 in R.iter(R.get(v1259,R.num("1"))) do
if true then
local v1261 = v1260

R.call(P["push_back"],v1249,R.bin("+",v1253,v1261))
end end
elseif R.bin("==",v1254,"labeled") then
R.call(P["push_back"],v1249,R.bin("+",v1253,"do"))
R.call(P["push_back"],v1249,R.bin("+",v1253,"    local unused = (function()"))
local v1262 = R.call(v933,v1252,R.get(v1250,R.num("1")))
R.call(v948,v1249,R.get(v1250,R.num("2")),R.bin("+",v1251,R.num("2")),v1262)
R.call(P["push_back"],v1249,R.bin("+",v1253,"    end)()"))
R.call(P["push_back"],v1249,R.bin("+",v1253,"end"))
elseif R.bin("==",v1254,"break_label") then
if R.call(v934,v1252,R.get(v1250,R.num("1"))) then
R.call(P["push_back"],v1249,R.bin("+",v1253,"do return end"))
else
R.call(v295["fail"],R.bin("+","unknown break label ",R.get(v1250,R.num("1"))))
end
elseif R.bin("==",v1254,"assign") then
local v1263 = R.get(v1250,R.num("1"))
if R.bin("==",R.get(v1263,R.num("0")),"var") then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1253,"v_"),R.call(v925,R.get(v1263,R.num("1"))))," = "),R.call(v947,R.get(v1250,R.num("2")),v1252)))
elseif R.bin("==",R.get(v1263,R.num("0")),"index") then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1253,"R.set("),R.call(v951,R.get(v1263,R.num("1")),v1252)),", "),R.call(v947,R.get(v1263,R.num("2")),v1252)),", "),R.call(v947,R.get(v1250,R.num("2")),v1252)),")"))
elseif R.bin("==",R.get(v1263,R.num("0")),"field") then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1253,"R.set("),R.call(v951,R.get(v1263,R.num("1")),v1252)),", R.atom("),R.call(v937,R.get(v1263,R.num("2")))),"), "),R.call(v947,R.get(v1250,R.num("2")),v1252)),")"))
else
R.call(v295["fail"],"unsupported assignment target")
end
elseif R.bin("==",v1254,"expr") then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",v1253,"do local unused = "),R.call(v947,R.get(v1250,R.num("1")),v1252))," end"))
elseif R.bin("==",v1254,"return") then
local v1264 = R.call(v947,R.get(v1250,R.num("1")),v1252)
if R.bin(">",R.call(P["len"],R.call(v924,v1252,R.num("8"))),R.num("0")) then
local v1265 = R.call(v779["type_encode"],R.get(v1252,R.num("8")),R.call(v924,v1252,R.num("9")),R.call(v924,v1252,R.num("7")))
local v1266 = R.call(v779["type_display"],R.get(v1252,R.num("8")),R.call(v924,v1252,R.num("9")),R.call(v924,v1252,R.num("7")))
v1264 = R.assign(v1264,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",v1264),","),R.call(v937,v1265)),",G,"),R.call(v937,v1266)),")"))
end
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",v1253,"do return "),v1264)," end"))
elseif R.bin("==",v1254,"break") then
R.call(P["push_back"],v1249,R.bin("+",v1253,"do break end"))
elseif R.bin("==",v1254,"break_value") then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",v1253,"do _result = "),R.call(v947,R.get(v1250,R.num("1")),v1252)),"; break end"))
elseif R.bin("==",v1254,"send") then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1253,"R.send("),R.call(v947,R.get(v1250,R.num("1")),v1252)),", "),R.call(v947,R.get(v1250,R.num("2")),v1252)),")"))
elseif R.bin("==",v1254,"go") then
R.call(v949,v1249,R.get(v1250,R.num("1")),v1251,v1252)
elseif R.bin("==",v1254,"yield") then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",v1253,"emitValue("),R.call(v947,R.get(v1250,R.num("1")),v1252)),")"))
elseif R.bin("==",v1254,"select") then
R.call(v950,v1249,v1250,v1251,v1252)
elseif R.bin("==",v1254,"if") then
local v1267 = R.get(v1250,R.num("1"))
local v1268 = R.get(v1250,R.num("2"))
local v1269 = true
for v1270 in R.iter(v1267) do
if true then
local v1271 = v1270

if v1269 then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",v1253,"if "),R.call(v947,R.get(v1271,R.num("0")),v1252))," then"))
v1269 = R.assign(v1269,false)
else
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",v1253,"elseif "),R.call(v947,R.get(v1271,R.num("0")),v1252))," then"))
end
R.call(v948,v1249,R.get(v1271,R.num("1")),R.bin("+",v1251,R.num("1")),v1252)
end end
if R.bin(">",R.call(P["len"],v1268),R.num("0")) then
R.call(P["push_back"],v1249,R.bin("+",v1253,"else"))
R.call(v948,v1249,v1268,R.bin("+",v1251,R.num("1")),v1252)
end
R.call(P["push_back"],v1249,R.bin("+",v1253,"end"))
elseif R.bin("==",v1254,"while") then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",v1253,"while "),R.call(v947,R.get(v1250,R.num("1")),v1252))," do"))
R.call(v948,v1249,R.get(v1250,R.num("2")),R.bin("+",v1251,R.num("1")),v1252)
R.call(P["push_back"],v1249,R.bin("+",v1253,"end"))
elseif R.bin("==",v1254,"for") then
local v1272 = R.call(v947,R.get(v1250,R.num("2")),v1252)
if (R.bin(">",R.call(P["len"],v1250),R.num("4")) and R.get(v1250,R.num("4"))) then
v1272 = R.assign(v1272,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1272),")"))
end
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",v1253,"for _item in R.iter("),v1272),") do"))
local v1273 = R.list()
local v1274 = R.call(v960,R.get(v1250,R.num("1")),"_item",v1273,v1252)
if R.bin("!=",R.get(v1274,R.num("0")),"true") then
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",v1253,"    if "),R.get(v1274,R.num("0")))," then"))
for v1275 in R.iter(R.get(v1274,R.num("1"))) do
if true then
local v1276 = v1275

R.call(P["push_back"],v1249,R.bin("+",R.bin("+",v1253,"        "),v1276))
end end
R.call(v948,v1249,R.get(v1250,R.num("3")),R.bin("+",v1251,R.num("2")),v1252)
R.call(P["push_back"],v1249,R.bin("+",v1253,"    end"))
else
for v1277 in R.iter(R.get(v1274,R.num("1"))) do
if true then
local v1278 = v1277

R.call(P["push_back"],v1249,R.bin("+",R.bin("+",v1253,"    "),v1278))
end end
R.call(v948,v1249,R.get(v1250,R.num("3")),R.bin("+",v1251,R.num("1")),v1252)
end
R.call(P["push_back"],v1249,R.bin("+",v1253,"end"))
elseif (R.bin("==",v1254,"fun") or R.bin("==",v1254,"op")) then
if R.bin("==",R.get(v1250,R.num("0")),"fun") then
local v1279 = R.bin("+","v_",R.call(v925,R.get(v1250,R.num("1"))))
R.call(v919,R.get(v1252,R.num("5")),R.get(v1250,R.num("1")))
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",v1253,"local "),v1279))
R.call(v968,v1249,v1250,v1279,v1252)
end
elseif R.bin("==",v1254,"mod") then
local v1280 = R.call(v929,v1252,R.get(v1250,R.num("1")))
if R.bin("==",v1280,"") then
v1280 = R.assign(v1280,R.call(v931,v1252,"mod"))
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",v1253,"local "),v1280))
end
R.call(v928,v1252,R.get(v1250,R.num("1")),v1280)
R.call(P["push_back"],v1249,R.bin("+",v1253,"do"))
R.call(P["push_back"],v1249,R.bin("+",R.bin("+",R.bin("+",v1253,"    "),v1280)," = {__module=true}"))
local v1281 = R.list()
R.call(v922,R.get(v1250,R.num("2")),v1281)
local v1282 = R.call(v932,v1252,v1281)
R.set(v1282,R.num("12"),R.list())
R.call(v967,v1249,v1280,R.get(v1250,R.num("2")),R.bin("+",v1251,R.num("1")),v1282)
R.call(P["push_back"],v1249,R.bin("+",v1253,"end"))
elseif R.bin("==",v1254,"use") then
R.call(v966,R.get(v1250,R.num("1")),v1252)
elseif R.bin("==",v1254,"use_legacy") then
do return R["None"] end
elseif R.bin("==",v1254,"typedef") then
do return R["None"] end
else
R.call(v295["fail"],R.bin("+","unsupported statement ",v1254))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_stmt") end)
v913["cg_stmt"] = v952
v953 = R.fn("cg_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1283 = R.patternArg(A,K,0,"lines")
local v1284 = R.patternArg(A,K,1,"stmts")
local v1285 = R.patternArg(A,K,2,"level")
local v1286 = R.patternArg(A,K,3,"ctx")

do
local v1287 = R.num("0")
while R.bin("<",v1287,R.call(P["len"],v1284)) do
if (R.bin("==",v1287,R.bin("-",R.call(P["len"],v1284),R.num("1"))) and R.bin("==",R.get(R.get(v1284,v1287),R.num("0")),"expr")) then
R.call(P["push_back"],v1283,R.bin("+",R.bin("+",R.bin("+",R.call(v943,v1285),"do return "),R.call(v947,R.get(R.get(v1284,v1287),R.num("1")),v1286))," end"))
else
R.call(v952,v1283,R.get(v1284,v1287),v1285,v1286)
end
v1287 = R.assign(v1287,R.bin("+",v1287,R.num("1")))
end
R.call(P["push_back"],v1283,R.bin("+",R.call(v943,v1285),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_branch_body") end)
v913["cg_branch_body"] = v953
v954 = R.fn("cg_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1288 = R.patternArg(A,K,0,"node")
local v1289 = R.patternArg(A,K,1,"ctx")

do
local v1290 = R.list("(function()")
local v1291 = R.get(v1288,R.num("1"))
local v1292 = R.get(v1288,R.num("2"))
local v1293 = true
for v1294 in R.iter(v1291) do
if true then
local v1295 = v1294

if v1293 then
R.call(P["push_back"],v1290,R.bin("+",R.bin("+","    if ",R.call(v947,R.get(v1295,R.num("0")),v1289))," then"))
v1293 = R.assign(v1293,false)
else
R.call(P["push_back"],v1290,R.bin("+",R.bin("+","    elseif ",R.call(v947,R.get(v1295,R.num("0")),v1289))," then"))
end
R.call(v953,v1290,R.get(v1295,R.num("1")),R.num("2"),v1289)
end end
if R.bin(">",R.call(P["len"],v1292),R.num("0")) then
R.call(P["push_back"],v1290,"    else")
R.call(v953,v1290,v1292,R.num("2"),v1289)
end
R.call(P["push_back"],v1290,"    end")
R.call(P["push_back"],v1290,"    do return R.None end")
R.call(P["push_back"],v1290,"end)()")
do return R.call(P["join"],v1290,"\n") end

end
return R.None
end end
error("no matching clause for cg_if_expr") end)
v913["cg_if_expr"] = v954
v955 = R.fn("cg_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1296 = R.patternArg(A,K,0,"node")
local v1297 = R.patternArg(A,K,1,"ctx")

do
local v1298 = R.list("(function()")
local v1299 = R.get(v1296,R.num("1"))
local v1300 = R.call(v947,R.get(v1299,R.num("0")),v1297)
if R.bin(">",R.call(P["len"],v1299),R.num("1")) then
local v1301 = R.list()
for v1302 in R.iter(v1299) do
if true then
local v1303 = v1302

R.call(P["push_back"],v1301,R.call(v947,v1303,v1297))
end end
v1300 = R.assign(v1300,R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1301,", ")),")"))
end
R.call(P["push_back"],v1298,R.bin("+","    local _match_val = ",v1300))
for v1304 in R.iter(R.get(v1296,R.num("2"))) do
if true then
local v1305 = v1304

local v1306 = R.get(v1305,R.num("0"))
local v1307 = R.get(v1305,R.num("1"))
local v1308 = R.get(v1305,R.num("2"))
local v1309 = R.list()
local v1310 = R.call(v960,v1306,"_match_val",v1309,v1297)
local v1311 = R.get(v1310,R.num("0"))
local v1312 = R.get(v1310,R.num("1"))
R.call(P["push_back"],v1298,R.bin("+",R.bin("+","    if ",v1311)," then"))
for v1313 in R.iter(v1312) do
if true then
local v1314 = v1313

R.call(P["push_back"],v1298,R.bin("+","        ",v1314))
end end
if R.bin(">",R.call(P["len"],v1307),R.num("0")) then
R.call(P["push_back"],v1298,R.bin("+",R.bin("+","        if ",R.call(v947,R.get(v1307,R.num("0")),v1297))," then"))
R.call(v953,v1298,v1308,R.num("3"),v1297)
R.call(P["push_back"],v1298,"        end")
else
R.call(v953,v1298,v1308,R.num("2"),v1297)
end
R.call(P["push_back"],v1298,"    end")
end end
R.call(P["push_back"],v1298,"    do return R.None end")
R.call(P["push_back"],v1298,"end)()")
do return R.call(P["join"],v1298,"\n") end

end
return R.None
end end
error("no matching clause for cg_match_expr") end)
v913["cg_match_expr"] = v955
v956 = R.fn("cg_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1315 = R.patternArg(A,K,0,"node")
local v1316 = R.patternArg(A,K,1,"ctx")

do
local v1317 = R.list("(function()","    local _result = R.None")
local v1318 = R.get(v1315,R.num("1"))
local v1319 = R.get(v1315,R.num("2"))
local v1320 = R.get(v1315,R.num("3"))
local v1321 = R.get(v1315,R.num("4"))
local v1322 = R.get(v1315,R.num("5"))
if R.bin("==",v1318,"while") then
R.call(P["push_back"],v1317,R.bin("+",R.bin("+","    while ",R.call(v947,v1319,v1316))," do"))
R.call(v948,v1317,v1322,R.num("2"),v1316)
R.call(P["push_back"],v1317,"    end")
elseif R.bin("==",v1318,"loop") then
R.call(P["push_back"],v1317,"    while true do")
R.call(v948,v1317,v1322,R.num("2"),v1316)
R.call(P["push_back"],v1317,"    end")
else
local v1323 = R.call(v947,v1321,v1316)
if R.bin("==",v1318,"efor") then
v1323 = R.assign(v1323,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1323),")"))
end
R.call(P["push_back"],v1317,R.bin("+",R.bin("+","    for _item in R.iter(",v1323),") do"))
local v1324 = R.list()
local v1325 = R.call(v960,v1320,"_item",v1324,v1316)
local v1326 = R.get(v1325,R.num("0"))
local v1327 = R.get(v1325,R.num("1"))
if R.bin("!=",v1326,"true") then
R.call(P["push_back"],v1317,R.bin("+",R.bin("+","        if ",v1326)," then"))
for v1328 in R.iter(v1327) do
if true then
local v1329 = v1328

R.call(P["push_back"],v1317,R.bin("+","            ",v1329))
end end
R.call(v948,v1317,v1322,R.num("3"),v1316)
R.call(P["push_back"],v1317,"        end")
else
for v1330 in R.iter(v1327) do
if true then
local v1331 = v1330

R.call(P["push_back"],v1317,R.bin("+","        ",v1331))
end end
R.call(v948,v1317,v1322,R.num("2"),v1316)
end
R.call(P["push_back"],v1317,"    end")
end
R.call(P["push_back"],v1317,"    do return _result end")
R.call(P["push_back"],v1317,"end)()")
do return R.call(P["join"],v1317,"\n") end

end
return R.None
end end
error("no matching clause for cg_loop_expr") end)
v913["cg_loop_expr"] = v956
v957 = R.fn("seen_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"seen","name"},false,false) then
local v1332 = R.patternArg(A,K,0,"seen")
local v1333 = R.patternArg(A,K,1,"name")

do
for v1334 in R.iter(v1332) do
if true then
local v1335 = v1334

if R.bin("==",R.get(v1335,R.num("0")),v1333) then
do return R.get(v1335,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for seen_find") end)
v913["seen_find"] = v957
v958 = R.fn("unwrap_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1336 = R.patternArg(A,K,0,"pat")

do
if R.bin("==",R.get(v1336,R.num("0")),"pann") then
do return R.call(v958,R.get(v1336,R.num("1"))) end
end
do return v1336 end

end
return R.None
end end
error("no matching clause for unwrap_pattern") end)
v913["unwrap_pattern"] = v958
v959 = R.fn("pat_arg_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1337 = R.patternArg(A,K,0,"pat")

do
local v1338 = R.call(v958,v1337)
if R.bin("==",R.get(v1338,R.num("0")),"pvar") then
do return R.call(v937,R.get(v1338,R.num("1"))) end
end
do return "false" end

end
return R.None
end end
error("no matching clause for pat_arg_name") end)
v913["pat_arg_name"] = v959
v960 = R.fn("pat_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","val","seen","ctx"},false,false) then
local v1339 = R.patternArg(A,K,0,"pat")
local v1340 = R.patternArg(A,K,1,"val")
local v1341 = R.patternArg(A,K,2,"seen")
local v1342 = R.patternArg(A,K,3,"ctx")

do
local v1343 = R.get(v1339,R.num("0"))
if R.bin("==",v1343,"pann") then
local v1344 = R.call(v779["type_encode"],R.get(v1339,R.num("2")),R.call(v924,v1342,R.num("9")),R.call(v924,v1342,R.num("7")))
local v1345 = R.call(v960,R.get(v1339,R.num("1")),v1340,v1341,v1342)
local v1346 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternTyped(",v1340),", "),R.call(v937,v1344)),", G)")
if R.bin("!=",R.get(v1345,R.num("0")),"true") then
v1346 = R.assign(v1346,R.bin("+",R.bin("+",v1346," and "),R.get(v1345,R.num("0"))))
end
do return R.list(v1346,R.get(v1345,R.num("1"))) end
end
if R.bin("==",v1343,"pwild") then
do return R.list("true",R.list()) end
end
if R.bin("==",v1343,"pvar") then
local v1347 = R.get(v1339,R.num("1"))
local v1348 = R.call(v957,v1341,v1347)
if R.bin("!=",v1348,"") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1340),", "),v1348),")"),R.list()) end
end
R.call(P["push_back"],v1341,R.list(v1347,v1340))
do return R.list("true",R.list(R.bin("+",R.bin("+",R.bin("+","local v_",R.call(v925,v1347))," = "),v1340))) end
end
if R.bin("==",v1343,"plit") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1340),", "),R.call(v947,R.get(v1339,R.num("1")),v1342)),")"),R.list()) end
end
if R.bin("==",v1343,"pprefix") then
local v1349 = R.call(v947,R.get(v1339,R.num("1")),v1342)
local v1350 = R.call(v960,R.get(v1339,R.num("2")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternAfter(",v1340),", "),v1349),")"),v1341,v1342)
local v1351 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternPrefix(",v1340),", "),v1349),")")
if R.bin("!=",R.get(v1350,R.num("0")),"true") then
v1351 = R.assign(v1351,R.bin("+",R.bin("+",v1351," and "),R.get(v1350,R.num("0"))))
end
do return R.list(v1351,R.get(v1350,R.num("1"))) end
end
if R.bin("==",v1343,"plist") then
local v1352 = R.get(v1339,R.num("1"))
local v1353 = R.get(v1339,R.num("2"))
local v1354 = R.list()
local v1355 = R.list()
if R.bin(">",R.call(P["len"],v1353),R.num("0")) then
R.call(P["push_back"],v1354,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternList(",v1340),", "),R.call(R["str"],R.call(P["len"],v1352))),")"))
else
R.call(P["push_back"],v1354,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1340),", "),R.call(v937,"List")),", "),R.call(R["str"],R.call(P["len"],v1352))),")"))
end
R.call(P["push_back"],v1354,R.bin("+",R.bin("+","R.patternShape(",v1340),", false)"))
local v1356 = R.num("0")
for v1357 in R.iter(v1352) do
if true then
local v1358 = v1357

local v1359 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1340),", "),R.call(R["str"],v1356)),")")
local v1360 = R.call(v960,v1358,v1359,v1341,v1342)
if R.bin("!=",R.get(v1360,R.num("0")),"true") then
R.call(P["push_back"],v1354,R.get(v1360,R.num("0")))
end
for v1361 in R.iter(R.get(v1360,R.num("1"))) do
if true then
local v1362 = v1361

R.call(P["push_back"],v1355,v1362)
end end
v1356 = R.assign(v1356,R.bin("+",v1356,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1353),R.num("0")) then
local v1363 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternRest(",v1340),", "),R.call(R["str"],R.call(P["len"],v1352))),")")
local v1364 = R.call(v960,R.get(v1353,R.num("0")),v1363,v1341,v1342)
if R.bin("!=",R.get(v1364,R.num("0")),"true") then
R.call(P["push_back"],v1354,R.get(v1364,R.num("0")))
end
for v1365 in R.iter(R.get(v1364,R.num("1"))) do
if true then
local v1366 = v1365

R.call(P["push_back"],v1355,v1366)
end end
end
do return R.list(R.call(P["join"],v1354," and "),v1355) end
end
if (R.bin("==",v1343,"ptag") or R.bin("==",v1343,"ptuple")) then
local v1367 = "Tuple"
local v1368 = false
if R.bin("==",v1343,"ptag") then
v1367 = R.assign(v1367,R.get(v1339,R.num("1")))
v1368 = R.assign(v1368,true)
end
local v1369 = R.get(v1339,R.num("1"))
if R.bin("==",v1343,"ptag") then
v1369 = R.assign(v1369,R.get(v1339,R.num("2")))
end
local v1370 = R.list()
local v1371 = R.list()
R.call(P["push_back"],v1370,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1340),", "),R.call(v937,v1367)),", "),R.call(R["str"],R.call(P["len"],v1369))),")"))
if v1368 then
R.call(P["push_back"],v1370,R.bin("+",R.bin("+","R.patternShape(",v1340),", true)"))
else
R.call(P["push_back"],v1370,R.bin("+",R.bin("+","R.patternShape(",v1340),", false)"))
end
local v1372 = R.num("0")
for v1373 in R.iter(v1369) do
if true then
local v1374 = v1373

local v1375 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1340),", "),R.call(R["str"],v1372)),")")
local v1376 = R.call(v960,v1374,v1375,v1341,v1342)
if R.bin("!=",R.get(v1376,R.num("0")),"true") then
R.call(P["push_back"],v1370,R.get(v1376,R.num("0")))
end
for v1377 in R.iter(R.get(v1376,R.num("1"))) do
if true then
local v1378 = v1377

R.call(P["push_back"],v1371,v1378)
end end
v1372 = R.assign(v1372,R.bin("+",v1372,R.num("1")))
end end
do return R.list(R.call(P["join"],v1370," and "),v1371) end
end
if R.bin("==",v1343,"pmap") then
local v1379 = R.get(v1339,R.num("1"))
local v1380 = R.get(v1339,R.num("2"))
local v1381 = R.get(v1339,R.num("3"))
local v1382 = R.list()
local v1383 = R.list()
R.call(P["push_back"],v1382,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternMap(",v1340),", "),R.call(v937,v1379)),")"))
local v1384 = R.num("0")
while R.bin("<",v1384,R.call(P["len"],v1380)) do
local v1385 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1340),", "),R.call(v947,R.get(v1380,v1384),v1342)),")")
R.call(P["push_back"],v1382,R.bin("+",v1385," ~= nil"))
local v1386 = R.call(v960,R.get(v1381,v1384),v1385,v1341,v1342)
if R.bin("!=",R.get(v1386,R.num("0")),"true") then
R.call(P["push_back"],v1382,R.get(v1386,R.num("0")))
end
for v1387 in R.iter(R.get(v1386,R.num("1"))) do
if true then
local v1388 = v1387

R.call(P["push_back"],v1383,v1388)
end end
v1384 = R.assign(v1384,R.bin("+",v1384,R.num("1")))
end
do return R.list(R.call(P["join"],v1382," and "),v1383) end
end
do return R.list("true",R.list()) end

end
return R.None
end end
error("no matching clause for pat_code") end)
v913["pat_code"] = v960
v961 = R.fn("stmts_have_yield",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1389 = R.patternArg(A,K,0,"stmts")

do
for v1390 in R.iter(v1389) do
if true then
local v1391 = v1390

local v1392 = R.get(v1391,R.num("0"))
if R.bin("==",v1392,"yield") then
do return true end
end
if R.bin("==",v1392,"if") then
for v1393 in R.iter(R.get(v1391,R.num("1"))) do
if true then
local v1394 = v1393

if R.call(v961,R.get(v1394,R.num("1"))) then
do return true end
end
end end
if R.call(v961,R.get(v1391,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1392,"while") then
if R.call(v961,R.get(v1391,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1392,"for") then
if R.call(v961,R.get(v1391,R.num("3"))) then
do return true end
end
elseif R.bin("==",v1392,"labeled") then
if R.call(v961,R.get(v1391,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1392,"select") then
for v1395 in R.iter(R.get(v1391,R.num("1"))) do
if true then
local v1396 = v1395

if (R.bin("==",R.get(v1396,R.num("0")),"recv") or R.bin("==",R.get(v1396,R.num("0")),"send")) then
if R.call(v961,R.get(v1396,R.num("3"))) then
do return true end
end
elseif R.call(v961,R.get(v1396,R.num("1"))) then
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
v913["stmts_have_yield"] = v961
v962 = R.fn("cg_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","clause","level","ctx"},false,false) then
local v1397 = R.patternArg(A,K,0,"lines")
local v1398 = R.patternArg(A,K,1,"clause")
local v1399 = R.patternArg(A,K,2,"level")
local v1400 = R.patternArg(A,K,3,"ctx")

do
local v1401 = R.get(v1398,R.num("0"))
local v1402 = R.get(v1398,R.num("2"))
local v1403 = R.get(v1398,R.num("3"))
local v1404 = R.list()
local v1405 = R.list()
if R.bin(">",R.call(P["len"],v1398),R.num("6")) then
v1404 = R.assign(v1404,R.get(v1398,R.num("6")))
end
if R.bin(">",R.call(P["len"],v1398),R.num("7")) then
v1405 = R.assign(v1405,R.get(v1398,R.num("7")))
end
local v1406 = R.list()
for v1407 in R.iter(v1401) do
if true then
local v1408 = v1407

R.call(P["push_back"],v1406,R.call(v959,v1408))
end end
local v1409 = R.bin("+",R.bin("+","{",R.call(P["join"],v1406,", ")),"}")
local v1410 = R.list()
local v1411 = R.list()
local v1412 = R.list()
local v1413 = "false"
if R.bin(">",R.call(P["len"],v1404),R.num("0")) then
v1413 = R.assign(v1413,"true")
end
local v1414 = "false"
if R.bin(">",R.call(P["len"],v1405),R.num("0")) then
v1414 = R.assign(v1414,"true")
end
R.call(P["push_back"],v1410,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1409),","),v1413),","),v1414),")"))
local v1415 = R.num("0")
for v1416 in R.iter(v1401) do
if true then
local v1417 = v1416

local v1418 = R.call(v959,v1417)
local v1419 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1415)),", "),v1418),")")
local v1420 = R.call(v960,v1417,v1419,v1412,v1400)
if R.bin("!=",R.get(v1420,R.num("0")),"true") then
R.call(P["push_back"],v1410,R.get(v1420,R.num("0")))
end
for v1421 in R.iter(R.get(v1420,R.num("1"))) do
if true then
local v1422 = v1421

R.call(P["push_back"],v1411,v1422)
end end
v1415 = R.assign(v1415,R.bin("+",v1415,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1404),R.num("0")) then
local v1423 = R.call(v960,v1404,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1401))),")"),v1412,v1400)
if R.bin("!=",R.get(v1423,R.num("0")),"true") then
R.call(P["push_back"],v1410,R.get(v1423,R.num("0")))
end
for v1424 in R.iter(R.get(v1423,R.num("1"))) do
if true then
local v1425 = v1424

R.call(P["push_back"],v1411,v1425)
end end
end
if R.bin(">",R.call(P["len"],v1405),R.num("0")) then
local v1426 = R.call(v960,v1405,R.bin("+",R.bin("+","R.patternKeys(K,",v1409),")"),v1412,v1400)
if R.bin("!=",R.get(v1426,R.num("0")),"true") then
R.call(P["push_back"],v1410,R.get(v1426,R.num("0")))
end
for v1427 in R.iter(R.get(v1426,R.num("1"))) do
if true then
local v1428 = v1427

R.call(P["push_back"],v1411,v1428)
end end
end
local v1429 = R.call(v943,v1399)
local v1430 = R.call(v943,R.bin("+",v1399,R.num("1")))
local v1431 = R.call(v943,R.bin("+",v1399,R.num("2")))
R.call(P["push_back"],v1397,R.bin("+",v1429,"do"))
R.call(P["push_back"],v1397,R.bin("+",v1430,"local G={}"))
R.call(P["push_back"],v1397,R.bin("+",R.bin("+",R.bin("+",v1430,"if "),R.call(P["join"],v1410," and "))," then"))
for v1432 in R.iter(v1411) do
if true then
local v1433 = v1432

R.call(P["push_back"],v1397,R.bin("+",v1431,v1433))
end end
if R.call(v961,v1403) then
if R.bin(">",R.call(P["len"],v1402),R.num("0")) then
R.call(P["push_back"],v1397,R.bin("+",R.bin("+",R.bin("+",v1431,"if "),R.call(v947,R.get(v1402,R.num("0")),v1400))," then"))
R.call(P["push_back"],v1397,R.bin("+",R.call(v943,R.bin("+",v1399,R.num("3"))),"return R.generator(function(emitValue)"))
R.call(v948,v1397,v1403,R.bin("+",v1399,R.num("4")),v1400)
R.call(P["push_back"],v1397,R.bin("+",R.call(v943,R.bin("+",v1399,R.num("3"))),"end)"))
R.call(P["push_back"],v1397,R.bin("+",v1431,"end"))
R.call(P["push_back"],v1397,R.bin("+",v1431,"do return R.None end"))
else
R.call(P["push_back"],v1397,R.bin("+",v1431,"return R.generator(function(emitValue)"))
R.call(v948,v1397,v1403,R.bin("+",v1399,R.num("3")),v1400)
R.call(P["push_back"],v1397,R.bin("+",v1431,"end)"))
end
elseif R.bin(">",R.call(P["len"],v1402),R.num("0")) then
R.call(P["push_back"],v1397,R.bin("+",R.bin("+",R.bin("+",v1431,"if "),R.call(v947,R.get(v1402,R.num("0")),v1400))," then"))
R.call(v948,v1397,v1403,R.bin("+",v1399,R.num("3")),v1400)
R.call(P["push_back"],v1397,R.bin("+",R.call(v943,R.bin("+",v1399,R.num("3"))),"do return R.None end"))
R.call(P["push_back"],v1397,R.bin("+",v1431,"end"))
else
R.call(v948,v1397,v1403,R.bin("+",v1399,R.num("2")),v1400)
R.call(P["push_back"],v1397,R.bin("+",v1431,"do return R.None end"))
end
R.call(P["push_back"],v1397,R.bin("+",v1430,"end"))
R.call(P["push_back"],v1397,R.bin("+",v1429,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_clause") end)
v913["cg_clause"] = v962
v963 = R.fn("cg_wrappers",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","name","clause","level","ctx"},false,false) then
local v1434 = R.patternArg(A,K,0,"lines")
local v1435 = R.patternArg(A,K,1,"name")
local v1436 = R.patternArg(A,K,2,"clause")
local v1437 = R.patternArg(A,K,3,"level")
local v1438 = R.patternArg(A,K,4,"ctx")

do
local v1439 = R.get(v1436,R.num("0"))
local v1440 = R.get(v1436,R.num("1"))
local v1441 = R.call(P["len"],v1439)
local v1442 = R.neg(R.num("1"))
local v1443 = R.num("0")
while R.bin("<",v1443,v1441) do
if (R.bin(">",R.call(P["len"],R.get(v1440,v1443)),R.num("0")) and R.bin("<",v1442,R.num("0"))) then
v1442 = R.assign(v1442,v1443)
end
v1443 = R.assign(v1443,R.bin("+",v1443,R.num("1")))
end
if R.bin("<",v1442,R.num("0")) then
do return R["None"] end
end
local v1444 = v1442
while R.bin("<",v1444,v1441) do
local v1445 = R.list()
local v1446 = R.num("0")
while R.bin("<",v1446,v1444) do
R.call(P["push_back"],v1445,R.call(v959,R.get(v1439,v1446)))
v1446 = R.assign(v1446,R.bin("+",v1446,R.num("1")))
end
local v1447 = R.bin("+",R.bin("+","{",R.call(P["join"],v1445,", ")),"}")
local v1448 = R.list()
local v1449 = R.list()
local v1450 = R.list()
R.call(P["push_back"],v1448,R.bin("+",R.bin("+","R.patternArgs(A,K,",v1447),",false,false)"))
v1446 = R.assign(v1446,R.num("0"))
while R.bin("<",v1446,v1444) do
local v1451 = R.call(v959,R.get(v1439,v1446))
local v1452 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1446)),", "),v1451),")")
local v1453 = R.call(v960,R.get(v1439,v1446),v1452,v1450,v1438)
if R.bin("!=",R.get(v1453,R.num("0")),"true") then
R.call(P["push_back"],v1448,R.get(v1453,R.num("0")))
end
for v1454 in R.iter(R.get(v1453,R.num("1"))) do
if true then
local v1455 = v1454

R.call(P["push_back"],v1449,v1455)
end end
v1446 = R.assign(v1446,R.bin("+",v1446,R.num("1")))
end
local v1456 = R.call(v943,v1437)
local v1457 = R.call(v943,R.bin("+",v1437,R.num("1")))
local v1458 = R.call(v943,R.bin("+",v1437,R.num("2")))
R.call(P["push_back"],v1434,R.bin("+",v1456,"do"))
R.call(P["push_back"],v1434,R.bin("+",v1457,"local G={}"))
R.call(P["push_back"],v1434,R.bin("+",R.bin("+",R.bin("+",v1457,"if "),R.call(P["join"],v1448," and "))," then"))
for v1459 in R.iter(v1449) do
if true then
local v1460 = v1459

R.call(P["push_back"],v1434,R.bin("+",v1458,v1460))
end end
local v1461 = R.list()
v1446 = R.assign(v1446,R.num("0"))
while R.bin("<",v1446,v1444) do
local v1462 = R.call(v959,R.get(v1439,v1446))
R.call(P["push_back"],v1461,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1446)),", "),v1462),")"))
v1446 = R.assign(v1446,R.bin("+",v1446,R.num("1")))
end
local v1463 = v1444
while R.bin("<",v1463,v1441) do
local v1464 = R.call(v958,R.get(v1439,v1463))
if R.bin("!=",R.get(v1464,R.num("0")),"pvar") then
R.call(v295["fail"],"default parameter must be a simple name")
end
local v1465 = R.get(v1464,R.num("1"))
local v1466 = R.call(v947,R.get(R.get(v1440,v1463),R.num("0")),v1438)
R.call(P["push_back"],v1434,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1458,"local v_"),R.call(v925,v1465))," = "),v1466))
R.call(P["push_back"],v1461,R.bin("+","v_",R.call(v925,v1465)))
v1463 = R.assign(v1463,R.bin("+",v1463,R.num("1")))
end
local v1467 = R.bin("+","R.call(",v1435)
if R.bin(">",R.call(P["len"],v1461),R.num("0")) then
v1467 = R.assign(v1467,R.bin("+",R.bin("+",v1467,", "),R.call(P["join"],v1461,", ")))
end
v1467 = R.assign(v1467,R.bin("+",v1467,")"))
R.call(P["push_back"],v1434,R.bin("+",R.bin("+",R.bin("+",v1458,"do return "),v1467)," end"))
R.call(P["push_back"],v1434,R.bin("+",v1457,"end"))
R.call(P["push_back"],v1434,R.bin("+",v1456,"end"))
v1444 = R.assign(v1444,R.bin("+",v1444,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_wrappers") end)
v913["cg_wrappers"] = v963
v964 = R.fn("collect_aliases",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1468 = R.patternArg(A,K,0,"stmts")

do
local v1469 = R.list()
for v1470 in R.iter(v1468) do
if true then
local v1471 = v1470

if R.bin("==",R.get(v1471,R.num("0")),"typedef") then
R.call(P["push_back"],v1469,R.list(R.get(v1471,R.num("1")),R.get(v1471,R.num("2")),R.call(v779["normalize_type_tokens"],R.get(v1471,R.num("3")))))
end
end end
do return v1469 end

end
return R.None
end end
error("no matching clause for collect_aliases") end)
v913["collect_aliases"] = v964
v965 = R.fn("clause_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","clause"},false,false) then
local v1472 = R.patternArg(A,K,0,"ctx")
local v1473 = R.patternArg(A,K,1,"clause")

do
local v1474 = R.list()
for v1475 in R.iter(R.get(v1473,R.num("0"))) do
if true then
local v1476 = v1475

R.call(v920,v1476,v1474)
end end
for v1477 in R.iter(R.get(v1473,R.num("1"))) do
if true then
local v1478 = v1477

if R.bin(">",R.call(P["len"],v1478),R.num("0")) then
R.call(v921,R.get(v1478,R.num("0")),v1474)
end
end end
R.call(v922,R.get(v1473,R.num("3")),v1474)
local v1479 = R.call(v932,v1472,v1474)
if R.bin(">",R.call(P["len"],v1473),R.num("5")) then
R.set(v1479,R.num("7"),R.get(v1473,R.num("5")))
else
R.set(v1479,R.num("7"),R.list())
end
if R.bin(">",R.call(P["len"],v1473),R.num("4")) then
R.set(v1479,R.num("8"),R.get(v1473,R.num("4")))
else
R.set(v1479,R.num("8"),R.list())
end
do return v1479 end

end
return R.None
end end
error("no matching clause for clause_ctx") end)
v913["clause_ctx"] = v965
v966 = R.fn("resolve_use_segments",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"segments","ctx"},false,false) then
local v1480 = R.patternArg(A,K,0,"segments")
local v1481 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1480),R.num("0")) then
do return R["None"] end
end
local v1482 = R.get(R.get(v1480,R.num("0")),R.num("1"))
local v1483 = ""
if R.bin("==",v1482,"FunTools") then
v1483 = R.assign(v1483,"R[\"FunTools\"]")
else
v1483 = R.assign(v1483,R.call(v927,v1481,v1482))
if R.bin("==",v1483,"") then
R.call(v295["fail"],R.bin("+","unknown module ",v1482))
end
end
if (R.bin("==",R.call(P["len"],v1480),R.num("1")) and R.bin("!=",v1482,"FunTools")) then
do return R["None"] end
end
local v1484 = R.num("1")
while R.bin("<",v1484,R.call(P["len"],v1480)) do
local v1485 = R.get(v1480,v1484)
local v1486 = R.get(v1485,R.num("0"))
if R.bin("==",v1486,"name") then
if R.bin("==",v1484,R.bin("-",R.call(P["len"],v1480),R.num("1"))) then
R.call(v928,v1481,R.get(v1485,R.num("1")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1483),", "),R.call(v937,R.get(v1485,R.num("1")))),")"))
else
v1483 = R.assign(v1483,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1483),", "),R.call(v937,R.get(v1485,R.num("1")))),")"))
end
elseif R.bin("==",v1486,"group") then
for v1487 in R.iter(R.get(v1485,R.num("1"))) do
if true then
local v1488 = v1487

R.call(v928,v1481,v1488,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1483),", "),R.call(v937,v1488)),")"))
end end
elseif R.bin("==",v1486,"all") then
R.call(v295["fail"],R.bin("+","use ... is not supported for module ",v1482))
end
v1484 = R.assign(v1484,R.bin("+",v1484,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_use_segments") end)
v913["resolve_use_segments"] = v966
v967 = R.fn("cg_module_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","table_var","body","level","ctx"},false,false) then
local v1489 = R.patternArg(A,K,0,"lines")
local v1490 = R.patternArg(A,K,1,"table_var")
local v1491 = R.patternArg(A,K,2,"body")
local v1492 = R.patternArg(A,K,3,"level")
local v1493 = R.patternArg(A,K,4,"ctx")

do
local v1494 = R.call(v943,v1492)
local v1495 = R.list()
for v1496 in R.iter(v1491) do
if true then
local v1497 = v1496

if R.bin("==",R.get(v1497,R.num("0")),"fun") then
local v1498 = R.call(v931,v1493,"fn")
R.call(v928,v1493,R.get(v1497,R.num("1")),v1498)
R.call(P["push_back"],v1495,R.bin("+","local ",v1498))
elseif R.bin("==",R.get(v1497,R.num("0")),"mod") then
local v1499 = R.call(v931,v1493,"mod")
R.call(v928,v1493,R.get(v1497,R.num("1")),v1499)
R.call(v930,v1493,R.get(v1497,R.num("1")),v1499)
R.call(P["push_back"],v1495,R.bin("+","local ",v1499))
end
end end
local v1500 = R.call(v923,R.call(v924,v1493,R.num("9")))
for v1501 in R.iter(R.call(v964,v1491)) do
if true then
local v1502 = v1501

R.call(P["push_back"],v1500,v1502)
end end
R.set(v1493,R.num("9"),v1500)
for v1503 in R.iter(v1491) do
if true then
local v1504 = v1503

if R.bin("==",R.get(v1504,R.num("0")),"use") then
R.call(v966,R.get(v1504,R.num("1")),v1493)
end
end end
for v1505 in R.iter(v1495) do
if true then
local v1506 = v1505

R.call(P["push_back"],v1489,R.bin("+",v1494,v1506))
end end
for v1507 in R.iter(v1491) do
if true then
local v1508 = v1507

local v1509 = R.get(v1508,R.num("0"))
if R.bin("==",v1509,"fun") then
local v1510 = R.call(v927,v1493,R.get(v1508,R.num("1")))
R.call(v968,v1489,v1508,v1510,v1493)
if (not R.call(v926,R.get(v1508,R.num("1")))) then
R.call(P["push_back"],v1489,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1494,v1490),"["),R.call(v937,R.get(v1508,R.num("1")))),"] = "),v1510))
end
elseif R.bin("==",v1509,"mod") then
R.call(v952,v1489,v1508,v1492,v1493)
local v1511 = R.call(v927,v1493,R.get(v1508,R.num("1")))
if (not R.call(v926,R.get(v1508,R.num("1")))) then
R.call(P["push_back"],v1489,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1494,v1490),"["),R.call(v937,R.get(v1508,R.num("1")))),"] = "),v1511))
end
elseif (R.bin("==",v1509,"use") or R.bin("==",v1509,"typedef")) then
do local unused = R["None"] end
elseif (R.bin("==",v1509,"decl") or R.bin("==",v1509,"decl_typed")) then
R.call(v952,v1489,v1508,v1492,v1493)
if (not R.call(v926,R.get(v1508,R.num("1")))) then
R.call(P["push_back"],v1489,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1494,v1490),"["),R.call(v937,R.get(v1508,R.num("1")))),"] = v_"),R.call(v925,R.get(v1508,R.num("1")))))
end
elseif R.bin("==",v1509,"assign") then
R.call(v952,v1489,v1508,v1492,v1493)
if (R.bin("==",R.get(R.get(v1508,R.num("1")),R.num("0")),"var") and (not R.call(v926,R.get(R.get(v1508,R.num("1")),R.num("1"))))) then
R.call(P["push_back"],v1489,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1494,v1490),"["),R.call(v937,R.get(R.get(v1508,R.num("1")),R.num("1")))),"] = v_"),R.call(v925,R.get(R.get(v1508,R.num("1")),R.num("1")))))
end
else
R.call(v952,v1489,v1508,v1492,v1493)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_module_body") end)
v913["cg_module_body"] = v967
v968 = R.fn("cg_fun_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","target","ctx"},false,false) then
local v1512 = R.patternArg(A,K,0,"lines")
local v1513 = R.patternArg(A,K,1,"node")
local v1514 = R.patternArg(A,K,2,"target")
local v1515 = R.patternArg(A,K,3,"ctx")

do
local v1516 = R.get(v1513,R.num("1"))
local v1517 = R.get(v1513,R.num("2"))
local v1518 = v1514
R.call(P["push_back"],v1512,R.bin("+",R.bin("+",R.bin("+",v1518," = R.fn("),R.call(v937,v1516)),", function(...) local A,K=R.args(...)"))
for v1519 in R.iter(v1517) do
if true then
local v1520 = v1519

local v1521 = R.call(v965,v1515,v1520)
R.call(v962,v1512,v1520,R.num("1"),v1521)
end end
for v1522 in R.iter(v1517) do
if true then
local v1523 = v1522

local v1524 = R.call(v965,v1515,v1523)
R.call(v963,v1512,v1518,v1523,R.num("1"),v1524)
end end
R.call(P["push_back"],v1512,R.bin("+",R.bin("+","    error(",R.call(v937,R.bin("+","no matching clause for ",v1516))),")"))
R.call(P["push_back"],v1512,"end)")
if (R.bin(">",R.call(P["len"],v1513),R.num("4")) and R.bin("!=",R.get(v1513,R.num("4")),"")) then
R.call(P["push_back"],v1512,R.bin("+",R.bin("+",v1514,"[R.atom(\"doc\")] = "),R.call(v937,R.get(v1513,R.num("4")))))
end
if R.bin(">",R.call(P["len"],v1513),R.num("3")) then
local v1525 = R.get(v1513,R.num("3"))
local v1526 = R.bin("-",R.call(P["len"],v1525),R.num("1"))
while R.bin(">=",v1526,R.num("0")) do
R.call(P["push_back"],v1512,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1514," = R.call("),R.call(v947,R.get(v1525,v1526),v1515)),", "),v1514),")"))
v1526 = R.assign(v1526,R.bin("-",v1526,R.num("1")))
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun_target") end)
v913["cg_fun_target"] = v968
v969 = R.fn("cg_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","prefix","ctx"},false,false) then
local v1527 = R.patternArg(A,K,0,"lines")
local v1528 = R.patternArg(A,K,1,"node")
local v1529 = R.patternArg(A,K,2,"prefix")
local v1530 = R.patternArg(A,K,3,"ctx")

do
R.call(v968,v1527,v1528,R.bin("+",v1529,R.get(v1528,R.num("1"))),v1530)
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun") end)
v913["cg_fun"] = v969
v970 = R.fn("gen_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","ctx"},false,false) then
local v1531 = R.patternArg(A,K,0,"stmts")
local v1532 = R.patternArg(A,K,1,"ctx")

do
R.set(v1532,R.num("0"),R.list())
for v1533 in R.iter(v1531) do
if true then
local v1534 = v1533

if R.bin("==",R.get(v1534,R.num("0")),"fun") then
R.call(P["push_back"],R.get(v1532,R.num("0")),R.get(v1534,R.num("1")))
end
end end
R.set(v1532,R.num("4"),R.list())
R.set(v1532,R.num("5"),R.list())
R.set(v1532,R.num("7"),R.list())
R.set(v1532,R.num("8"),R.list())
R.set(v1532,R.num("9"),R.list())
local v1535 = R.list()
for v1536 in R.iter(R.call(v924,v1532,R.num("15"))) do
if true then
local v1537 = v1536

R.call(P["push_back"],v1535,v1537)
end end
local v1538 = R.list()
for v1539 in R.iter(R.get(v1532,R.num("3"))) do
if true then
local v1540 = v1539

R.call(P["push_back"],v1538,R.list("mod",R.get(v1540,R.num("0")),R.get(v1540,R.num("1"))))
local v1541 = R.call(v931,v1532,"mod")
R.call(v930,v1532,R.get(v1540,R.num("0")),v1541)
R.call(v928,v1532,R.get(v1540,R.num("0")),v1541)
R.call(P["push_back"],v1535,R.bin("+","local ",v1541))
end end
for v1542 in R.iter(v1538) do
if true then
local v1543 = v1542

R.call(v952,v1535,v1543,R.num("0"),v1532)
end end
local v1544 = R.list()
for v1545 in R.iter(v1531) do
if true then
local v1546 = v1545

if (R.bin("==",R.get(v1546,R.num("0")),"decl") or R.bin("==",R.get(v1546,R.num("0")),"decl_typed")) then
R.call(v919,v1544,R.get(v1546,R.num("1")))
elseif R.bin("==",R.get(v1546,R.num("0")),"destructure") then
R.call(v920,R.get(v1546,R.num("1")),v1544)
end
end end
for v1547 in R.iter(v1544) do
if true then
local v1548 = v1547

R.call(P["push_back"],v1535,R.bin("+","local v_",R.call(v925,v1548)))
end end
for v1549 in R.iter(v1531) do
if true then
local v1550 = v1549

if (R.bin("==",R.get(v1550,R.num("0")),"mod") and R.bin("==",R.call(v929,v1532,R.get(v1550,R.num("1"))),"")) then
local v1551 = R.call(v931,v1532,"mod")
R.call(v930,v1532,R.get(v1550,R.num("1")),v1551)
R.call(v928,v1532,R.get(v1550,R.num("1")),v1551)
R.call(P["push_back"],v1535,R.bin("+","local ",v1551))
end
end end
R.set(v1532,R.num("9"),R.call(v964,v1531))
R.set(v1532,R.num("5"),R.list())
R.call(v922,v1531,R.get(v1532,R.num("5")))
for v1552 in R.iter(v1544) do
if true then
local v1553 = v1552

R.call(v919,R.get(v1532,R.num("5")),v1553)
end end
for v1554 in R.iter(v1531) do
if true then
local v1555 = v1554

if R.bin("==",R.get(v1555,R.num("0")),"use") then
R.call(v966,R.get(v1555,R.num("1")),v1532)
end
end end
for v1556 in R.iter(v1531) do
if true then
local v1557 = v1556

if R.bin("==",R.get(v1557,R.num("0")),"fun") then
R.call(v969,v1535,v1557,"simp_",v1532)
elseif R.bin("==",R.get(v1557,R.num("0")),"op") then
R.call(v968,v1535,v1557,R.bin("+",R.bin("+","R.ops[",R.call(v937,R.get(v1557,R.num("1")))),"]"),v1532)
else
R.call(v952,v1535,v1557,R.num("0"),v1532)
end
end end
do return R.call(P["join"],v1535,"\n") end

end
return R.None
end end
error("no matching clause for gen_program") end)
v913["gen_program"] = v970
end
local v1558 = {__module=true}
do
local v1559
v1559 = R.fn("runtime_bundle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","local R = {}\ndo\nlocal unpack = table.unpack or unpack\nlocal function pack(...) return {n = select('#', ...), ...} end\nlocal atoms = {}\nfunction R.atom(name)\n    if not atoms[name] then atoms[name] = {kind='Atom', name=name} end\n    return atoms[name]\nend\nfunction R.list(...) return {kind='List', ...} end\nfunction R.tuple(...) return {kind='Tuple', ...} end\nR.None = {kind='None', tag=true}\nfunction R.tag(name, ...)\n    if name == 'None' and select('#', ...) == 0 then return R.None end\n    return {kind=name, tag=true, ...}\nend\nfunction R.Ok(...) return R.tag('Ok', ...) end\nfunction R.Err(...) return R.tag('Err', ...) end\nfunction R.Some(...) return R.tag('Some', ...) end\n\n-- Numeric hooks are installed by the next chunk, not at runtime initialization.\nlocal function numeric(v) return R.numeric and R.numeric(v) or type(v)=='number' end\nlocal function less(a,b)\n    if R.compare and numeric(a) and numeric(b) then return R.compare(a,b)<0 end\n    return a<b\nend\nlocal function add(a,b)\n    if R.arith and numeric(a) and numeric(b) then return R.arith('+',a,b) end\n    return a+b\nend\nlocal function key(k)\n    if numeric(k) then return 'n' .. (R.numberKey and R.numberKey(k) or tostring(k)) end\n    if type(k)=='string' then return 's' .. k end\n    return k\nend\nlocal function index(i)\n    if type(i) ~= 'number' and numeric(i) then i = tonumber(R.numberKey(i)) end\n    assert(type(i)=='number' and i >= 0 and i % 1 == 0, 'expected nonnegative integer index')\n    return i\nend\n-- Keep index arithmetic separate: clx otherwise evaluates it for nonnumeric map keys.\nfunction R.offset(k) return index(k)+1 end\nfunction R.map(name, flat)\n    if type(name) ~= 'string' then return R.transform(name, flat) end\n    local m = {kind=name=='' and 'Map' or name, entries={}, order={}}\n    assert(#flat % 2 == 0, 'expected key/value pairs')\n    for i=1,#flat,2 do R.set(m, flat[i], flat[i+1]) end\n    return m\nend\nfunction R.get(o, k)\n    if type(o)=='string' then\n        local i = R.offset(k)\n        if i <= #o then return o:sub(i,i) end\n        return nil\n    end\n    if o.entries then\n        local e = o.entries[key(k)]\n        if e then return e.value end\n        return nil\n    end\n    if numeric(k) then return o[R.offset(k)] end\n    return o[k]\nend\nfunction R.set(o, k, v)\n    assert(v ~= nil, 'use None instead of nil')\n    if o.entries then\n        local id = key(k)\n        local e = o.entries[id]\n        if not e then\n            e = {key=k}\n            o.entries[id], o.order[#o.order+1] = e, e\n        end\n        e.value = v\n    else\n        local i = R.offset(k)\n        assert(o.kind=='List' and i <= #o, 'invalid list assignment')\n        o[i] = v\n    end\n    return v\nend\nfunction R.len(o) return type(o)=='table' and o.order and #o.order or #o end\nR.size = R.len\nfunction R.empty(o) return R.len(o)==0 end\nfunction R.is(o, kind, n)\n    return type(o)=='table' and o.kind==kind and (n==nil or R.len(o)==n)\nend\nlocal function equal(a,b,seen)\n    if rawequal(a,b) then return true end\n    if numeric(a) or numeric(b) then return numeric(a) and numeric(b) and key(a)==key(b) end\n    if type(a)~='table' or type(b)~='table' or not a.kind or a.kind~=b.kind then return false end\n    if a.tag~=b.tag or (not a.entries)~=(not b.entries) then return false end\n    if not (a.entries or a.tag or a.kind=='List' or a.kind=='Tuple') then return false end\n    if R.len(a)~=R.len(b) then return false end\n    if seen[a] and seen[a][b] then return true end\n    seen[a] = seen[a] or {}\n    seen[a][b] = true\n    if a.entries then\n        for id,e in pairs(a.entries) do\n            if not b.entries[id] or not equal(e.value,b.entries[id].value,seen) then return false end\n        end\n    else\n        for i=1,#a do if not equal(a[i],b[i],seen) then return false end end\n    end\n    return true\nend\nfunction R.eq(a,b) return equal(a,b,{}) end\nlocal function render(v,active)\n    if numeric(v) then return R.numberKey(v) end\n    if type(v)~='table' or not v.kind then return tostring(v) end\n    if active[v] then return '...' end\n    active[v] = true\n    local parts, left, right = {}, '(', ')'\n    if v.entries then\n        left, right = (v.kind=='Map' and '' or v.kind)..'{', '}'\n        for i,e in ipairs(v.order) do parts[i]=render(e.key,active)..': '..render(e.value,active) end\n    else\n        if v.tag then\n            left = v.kind..'('\n            if #v==0 then left,right=v.kind,'' end\n        elseif v.kind=='List' then left,right='[',']'\n        elseif v.kind=='Atom' then left,right='@'..v.name,''\n        elseif v.kind~='Tuple' then left,right='<'..v.kind..'>','' end\n        for i=1,#v do parts[i]=render(v[i],active) end\n    end\n    active[v]=nil\n    return left..table.concat(parts,', ')..right\nend\nfunction R.str(v) return render(v,{}) end\nfunction R.print(...)\n    local out = {}\n    for i=1,select('#',...) do out[i]=R.str(select(i,...)) end\n    print(table.concat(out,' '))\nend\n\nlocal tasks,current={},nil\nfunction R.generator(fn)\n    -- Capture a stable frame, not a parameter slot reused by clx on suspension.\n    local state={fn=fn}\n    local co = coroutine.create(function() state.fn(coroutine.yield) end)\n    return {kind='Generator', nextValue=function()\n        if coroutine.status(co)=='dead' then return nil end\n        while true do\n            local ok,v = coroutine.resume(co)\n            if not ok then error(v,0) end\n            if coroutine.status(co)=='dead' then return nil end\n            if not (current and current.wait) then return v end\n            -- Forward scheduler suspension through nested generator frames.\n            coroutine.yield()\n        end\n    end}\nend\nfunction R.iter(o)\n    if type(o)=='function' then return o end\n    if type(o)=='string' then return o:gmatch('.') end\n    if o.nextValue then return o.nextValue end\n    local i=0\n    return function()\n        i=i+1\n        if o.entries then\n            local e=o.order[i]\n            if e then return R.tuple(e.key,e.value) end\n            return nil\n        end\n        return o[i]\n    end\nend\nfunction R.enumerate(o,start)\n    return R.generator(function(emit)\n        local i=start or 0\n        for x in R.iter(o) do emit(R.tuple(i,x)); i=i+1 end\n    end)\nend\nfunction R.range(first,last,step)\n    if last==nil then first,last=0,first end\n    step=step or 1\n    assert(not R.eq(step,0),'zero range step')\n    return R.generator(function(emit)\n        local i, up=first,less(0,step)\n        while (up and less(i,last)) or (not up and less(last,i)) do\n            emit(i)\n            i=add(i,step)\n        end\n    end)\nend\nfunction R.collect(o)\n    local a=R.list()\n    for x in R.iter(o) do a[#a+1]=x end\n    return a\nend\nfunction R.transform(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then return R.Some(f(o[1])) end\n    if R.is(o,'Ok',1) then return R.Ok(f(o[1])) end\n    if R.is(o,'Err',1) then return o end\n    local a=R.list()\n    for x in R.iter(o) do R.push_back(a,f(x)) end\n    return a\nend\nfunction R.filter(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then if f(o[1]) then return o end return R.None end\n    local a=R.list()\n    for x in R.iter(o) do if f(x) then a[#a+1]=x end end\n    return a\nend\nfunction R.reduce(o,f,init)\n    local acc=init\n    for x in R.iter(o) do\n        if acc==nil then acc=x else acc=f(acc,x) end\n    end\n    return acc\nend\nfunction R.fold(o,init,f) return R.reduce(o,f,init) end\nfunction R.for_each(o,f) for x in R.iter(o) do f(x) end end\nR.foreach=R.for_each\nfunction R.any(o,f) for x in R.iter(o) do if f(x) then return true end end return false end\nfunction R.all(o,f) for x in R.iter(o) do if not f(x) then return false end end return true end\nfunction R.sum(o) return R.reduce(o,add,0) end\nfunction R.zip(a,b)\n    if a==R.None or R.is(a,'Some',1) or b==R.None or R.is(b,'Some',1) then\n        if R.is(a,'Some',1) and R.is(b,'Some',1) then return R.Some(R.tuple(a[1],b[1])) end\n        return R.None\n    end\n    local nextB=R.iter(b)\n    local out=R.list()\n    for x in R.iter(a) do\n        local y=nextB()\n        if y==nil then break end\n        out[#out+1]=R.tuple(x,y)\n    end\n    return out\nend\nfunction R.keys(m) return R.transform(m,function(p) return p[1] end) end\nfunction R.values(m) return R.transform(m,function(p) return p[2] end) end\n\n-- Vector capacity is a logical high-water mark; Lua manages physical storage.\nlocal function bound(a,i)\n    i=index(i)\n    assert(i<=#a,'index out of bounds')\n    return i\nend\nfunction R.at(a,i)\n    local v=R.get(a,i)\n    assert(v~=nil,'index out of bounds')\n    return v\nend\nfunction R.front(a) return R.at(a,0) end\nfunction R.back(a) return R.at(a,#a-1) end\nfunction R.capacity(a) return math.max(#a,a.cap or 0) end\nfunction R.reserve(a,n) a.cap=math.max(R.capacity(a),index(n)); return a end\nfunction R.shrink_to_fit(a) a.cap=#a; return a end\nfunction R.insert(a,i,v)\n    assert(v~=nil,'cannot insert nil')\n    table.insert(a,bound(a,i)+1,v)\n    return a\nend\nfunction R.push_back(a,v) return R.insert(a,#a,v) end\nfunction R.push_front(a,v) return R.insert(a,0,v) end\nR.push,R.append,R.emplace_back=R.push_back,R.push_back,R.push_back\nfunction R.remove(a,i)\n    R.reserve(a,#a)\n    R.at(a,i)\n    return table.remove(a,index(i)+1)\nend\nfunction R.pop_back(a) return R.remove(a,#a-1) end\nfunction R.pop_front(a) return R.remove(a,0) end\nR.pop=R.pop_back\nfunction R.erase(a,i,j)\n    if a.entries then\n        local id=key(i)\n        for p,e in ipairs(a.order) do\n            if e==a.entries[id] then table.remove(a.order,p); a.entries[id]=nil; break end\n        end\n        return a\n    end\n    i=bound(a,i)\n    j=bound(a,j or i+1)\n    assert(j>=i,'reversed erase range')\n    R.reserve(a,#a)\n    for p=i+1,#a do a[p]=a[p+j-i] end\n    return a\nend\nfunction R.clear(a)\n    if a.entries then a.entries,a.order={},{}; return a end\n    return R.erase(a,0,#a)\nend\nfunction R.resize(a,n,v)\n    n=index(n)\n    if n<#a then return R.erase(a,n,#a) end\n    if v==nil then v=R.None end\n    for i=#a+1,n do a[i]=v end\n    return a\nend\nfunction R.extend(a,b)\n    if a==b then b=R.collect(b) end\n    for x in R.iter(b) do a[#a+1]=x end\n    return a\nend\nfunction R.assign(a,b,v)\n    if a==b then return a end\n    R.clear(a)\n    if numeric(b) then return R.resize(a,b,v) end\n    return R.extend(a,b)\nend\nfunction R.slice(a,i,j)\n    if type(a)=='string' then\n        local n=#a\n        i=index(i or 0); j=index(j or n)\n        assert(j<=n,'string slice out of bounds')\n        assert(j>=i,'reversed string slice range')\n        return a:sub(i+1,j)\n    end\n    local out=R.list()\n    for p=bound(a,i or 0)+1,bound(a,j or #a) do out[#out+1]=a[p] end\n    return out\nend\nfunction R.swap(a,i,j)\n    if j==nil then\n        local tmp=R.collect(a)\n        R.assign(a,i); R.assign(i,tmp)\n    else\n        local x,y=R.at(a,i),R.at(a,j)\n        R.set(a,i,y); R.set(a,j,x)\n    end\n    return a\nend\nfunction R.reverse(a)\n    for i=1,math.floor(#a/2) do local j=#a-i+1; a[i],a[j]=a[j],a[i] end\n    return a\nend\nfunction R.sort(a,f)\n    if f then table.sort(a,function(x,y) return f(x,y) end) else table.sort(a,less) end\n    return a\nend\nfunction R.sorted(o,f) return R.sort(R.collect(o),f) end\nfunction R.find_if(o,f)\n    local i=0\n    for x in R.iter(o) do if f(x) then return i end; i=i+1 end\n    return -1\nend\nfunction R.find(o,v) return R.find_if(o,function(x) return R.eq(x,v) end) end\nfunction R.contains(o,v)\n    if type(o)=='string' then return type(v)=='string' and o:find(v,1,true)~=nil end\n    if type(o)=='table' and o.entries then return o.entries[key(v)]~=nil end\n    return R.find(o,v)~=-1\nend\nfunction R.count(o,v)\n    local n=0\n    for x in R.iter(o) do if R.eq(x,v) then n=n+1 end end\n    return n\nend\n\n-- FIFO queues with constant-time removal of losing select cases.\nlocal function push(q,node)\n    node.prev,node.owner=q.last,q\n    if q.last then q.last.next=node else q.first=node end\n    q.last=node\nend\nlocal function unlink(node)\n    local q=node.owner\n    if node.prev then node.prev.next=node.next else q.first=node.next end\n    if node.next then node.next.prev=node.prev else q.last=node.prev end\n    node.prev,node.next,node.owner=nil,nil,nil\nend\nlocal function cancel(w)\n    for _,node in ipairs(w) do unlink(node) end\nend\nlocal function register(w,q,i,v)\n    local node={waiter=w,i=i,value=v}\n    w[#w+1]=node\n    push(q,node)\nend\nlocal function wake(node,value,err)\n    local w=node.waiter\n    cancel(w)\n    w.i,w.value,w.err=node.i,value,err\n    if w.task then push(tasks,w.task) end\nend\nlocal function tick()\n    local t=tasks.first\n    unlink(t)\n    current=t\n    local result=pack(coroutine.resume(t.co))\n    current=nil\n    if coroutine.status(t.co)=='dead' then\n        t.result=result\n        while t.joiners.first do wake(t.joiners.first) end\n    elseif not t.wait then push(tasks,t) end\nend\nlocal function park(w)\n    if current then\n        -- Generator frames forward this suspension to the task coroutine.\n        current.wait=w\n        coroutine.yield()\n        current.wait=nil\n    else\n        while not w.i do\n            if not tasks.first then\n                cancel(w)\n                error('cooperative scheduler deadlock')\n            end\n            tick()\n        end\n    end\n    if w.err then error(w.err,0) end\n    return w.i,w.value\nend\nfunction R.spawn(fn,...)\n    local args=pack(...)\n    args.fn=fn\n    local t={kind='Task',joiners={},co=coroutine.create(function() return args.fn(unpack(args,1,args.n)) end)}\n    push(tasks,t)\n    return t\nend\nfunction R.join(t)\n    if not t.result then\n        local w={task=current}\n        register(w,t.joiners,1)\n        park(w)\n    end\n    local r=t.result\n    if not r[1] then error(r[2],0) end\n    return unpack(r,2,r.n)\nend\nfunction R.yield(...)\n    local co,main=coroutine.running()\n    if co and not main then return coroutine.yield(...) end\n    if tasks.first then tick() end\nend\nfunction R.channel(cap)\n    return {kind='Channel',limit=cap and index(cap) or math.huge,head=1,tail=0,queue={},send={},recv={}}\nend\nfunction R.chan(n) return R.channel(n or 0) end\nlocal function buffer(c,v)\n    c.tail=c.tail+1\n    c.queue[c.tail]=v\nend\nlocal function trySend(c,v)\n    assert(not c.closed,'closed channel')\n    if c.recv.first then wake(c.recv.first,v)\n    elseif c.tail-c.head+1<c.limit then buffer(c,v)\n    else return false end\n    return true\nend\nlocal function tryRecv(c)\n    local sender=c.send.first\n    if c.head<=c.tail then\n        local v=c.queue[c.head]\n        c.queue[c.head],c.head=nil,c.head+1\n        -- Reserve the freed slot before another sender can overtake this one.\n        if sender then buffer(c,sender.value); wake(sender) end\n        return true,v\n    end\n    if sender then wake(sender); return true,sender.value end\n    return c.closed,nil\nend\nfunction R.send(c,v)\n    assert(v~=nil,'cannot send nil')\n    if not trySend(c,v) then\n        local w={task=current}\n        register(w,c.send,1,v)\n        park(w)\n    end\nend\nfunction R.recv(c)\n    local ok,v=tryRecv(c)\n    if ok then return v end\n    local w={task=current}\n    register(w,c.recv,1)\n    local _,value=park(w)\n    return value\nend\nR.receive=R.recv\nfunction R.select(cases,hasDefault)\n    for _,case in ipairs(cases) do\n        assert(case[1]=='recv' or case[1]=='send','invalid select operation')\n        assert(case[2].kind=='Channel','expected channel')\n        assert(case[1]~='send' or case[3]~=nil,'cannot send nil')\n    end\n    -- Probe before registering so a select cannot rendezvous with itself.\n    for i,case in ipairs(cases) do\n        if case[1]=='recv' then\n            local ok,v=tryRecv(case[2])\n            if ok then return i,v end\n        elseif trySend(case[2],case[3]) then return i,nil end\n    end\n    if hasDefault then return 0,nil end\n    local w={task=current}\n    for i,case in ipairs(cases) do register(w,case[2][case[1]],i,case[3]) end\n    return park(w)\nend\nfunction R.close(c)\n    c.closed=true\n    while c.recv.first do wake(c.recv.first) end\n    while c.send.first do wake(c.send.first,nil,'closed channel') end\nend\n\nlocal ffi\nlocal function native()\n    if not ffi then\n        local ok,mod=pcall(require,'ffi')\n        assert(ok,'C interop requires LuaJIT ffi')\n        ffi=mod\n    end\n    return ffi\nend\nfunction R.cdef(decl) return native().cdef(decl) end\nfunction R.loadlib(name) return native().load(name) end\nfunction R.cstr(ptr) return native().string(ptr) end\n-- FFI returns 64-bit integers as cdata. Convert them to Simp numbers.\nfunction R.cvalue(v)\n    if type(v)~='cdata' then return v end\n    local s=tostring(v)\n    local digits=s:match('^(-?%d+)LL$') or s:match('^(-?%d+)ULL$')\n    if digits then return R.num(digits) end\n    return v\nend\n-- C takes machine numbers: convert arbitrary-precision values at the boundary.\nlocal function cplain(v)\n    if type(v)=='table' and R.numeric(v) then return tonumber(R.numberKey(v)) end\n    return v\nend\nfunction R.cargs(...)\n    local n=select('#',...)\n    local a={}\n    for i=1,n do a[i]=cplain((select(i,...))) end\n    return unpack(a,1,n)\nend\nlocal common_cdefs_ready=false\nlocal function ensure_common_cdefs()\n    if common_cdefs_ready then return end\n    native().cdef[[\nint abs(int);\nlong labs(long);\ndouble fabs(double);\ndouble sqrt(double);\ndouble pow(double, double);\ndouble floor(double);\ndouble ceil(double);\ndouble exp(double);\ndouble log(double);\ndouble sin(double);\ndouble cos(double);\ndouble tan(double);\nsize_t strlen(const char *);\nint strcmp(const char *, const char *);\nint toupper(int);\nint tolower(int);\n]]\n    common_cdefs_ready=true\nend\nR.C=setmetatable({}, {\n    __index=function(_,name) return function(...) ensure_common_cdefs(); return R.cvalue(native().C[name](R.cargs(...))) end end,\n    __call=function(_,name,...) ensure_common_cdefs(); return R.cvalue(native().C[name](R.cargs(...))) end\n})\nend\n\n-- Embedded after local R = {}. Magnitudes are unsigned decimal strings;\n-- scale counts fractional places. Keep native results short enough that\n-- LuaJIT's default tostring never rounds them or switches to exponent form.\ndo\n    local mt = {}\n    local function trim(s)\n        local i = s:find('[^0]')\n        return i and s:sub(i) or '0'\n    end\n\n    local function pad(s, n)\n        if s == '0' or n == 0 then return s end\n        return s .. string.rep('0', n)\n    end\n\n    local function make(sign, digits, scale)\n        digits = trim(digits)\n        if digits == '0' then return 0 end\n        if scale < 0 then\n            digits, scale = pad(digits, -scale), 0\n        elseif scale > 0 then\n            local last = #digits\n            while scale > 0 and digits:byte(last) == 48 do\n                last, scale = last - 1, scale - 1\n            end\n            digits = digits:sub(1, last)\n        end\n        if scale == 0 and #digits <= 14 then return sign * tonumber(digits) end\n        return setmetatable({sign = sign, digits = digits, scale = scale}, mt)\n    end\n\n    function R.num(s)\n        if type(s) ~= 'string' then error('expected numeric string') end\n        local body, exp = s:match('^([+-]?[%d.]+)[eE]([+-]?%d+)$')\n        local prefix, whole, frac = (body or s):match('^([+-]?)(%d*)%.?(%d*)$')\n        if not prefix or whole .. frac == '' then error('invalid number: ' .. s) end\n        exp = tonumber(exp or '0')\n        if exp < -1000000 or exp > 1000000 then error('decimal exponent out of range') end\n        return make(prefix == '-' and -1 or 1, whole .. frac, #frac - exp)\n    end\n\n    function R.numeric(v)\n        if type(v) == 'number' then return v > -math.huge and v < math.huge end\n        return type(v) == 'table' and getmetatable(v) == mt\n    end\n\n    local function parts(v)\n        if not R.numeric(v) then error('expected finite number') end\n        if type(v) == 'table' then return v.sign, v.digits, v.scale end\n        if v == 0 then return 1, '0', 0 end\n        if v % 1 ~= 0 then return parts(R.num(tostring(v))) end\n        local s = math.type and math.type(v) == 'integer' and tostring(v) or string.format('%.0f', v)\n        if v < 0 then return -1, s:sub(2), 0 end\n        return 1, s, 0\n    end\n\n    function R.numberKey(v)\n        local sign, d, k = parts(v)\n        if k >= #d then\n            d = '0.' .. string.rep('0', k - #d) .. d\n        elseif k > 0 then\n            d = d:sub(1, #d-k) .. '.' .. d:sub(#d-k+1)\n        end\n        return (sign < 0 and '-' or '') .. d\n    end\n\n    local function cmp(a, b)\n        if #a ~= #b then return #a < #b and -1 or 1 end\n        if a == b then return 0 end\n        return a < b and -1 or 1\n    end\n\n    local function align(a, i, b, j)\n        local k = math.max(i, j)\n        return pad(a, k-i), pad(b, k-j), k\n    end\n\n    function R.compare(x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if s ~= t then return s end\n        return s * cmp(align(a, i, b, j))\n    end\n\n    function R.neg(x)\n        local s, a, i = parts(x)\n        return make(-s, a, i)\n    end\n\n    -- Compute a + direction*b, with a >= b for subtraction.\n    local function combine(a, b, direction)\n        local out, carry = {}, 0\n        local n = math.max(#a, #b)\n        for p = 0, n-1 do\n            local x = p < #a and a:byte(#a-p)-48 or 0\n            local y = p < #b and b:byte(#b-p)-48 or 0\n            local z = x + direction*y + carry\n            out[n-p+1] = string.char(48 + z%10)\n            carry = math.floor(z/10)\n        end\n        out[1] = carry == 1 and '1' or ''\n        return trim(table.concat(out))\n    end\n\n    -- Base 10^6 keeps each multiply-accumulate below 2^53 on LuaJIT.\n    local function chunks(d)\n        local v = {}\n        for i = #d, 1, -6 do v[#v+1] = tonumber(d:sub(math.max(1, i-5), i)) end\n        return v\n    end\n\n    local function mul(a, b)\n        if a == '0' or b == '0' then return '0' end\n        local x, y, out = chunks(a), chunks(b), {}\n        for i = 1, #x do\n            local carry = 0\n            for j = 1, #y do\n                local p = i+j-1\n                local z = x[i]*y[j] + (out[p] or 0) + carry\n                out[p], carry = z%1000000, math.floor(z/1000000)\n            end\n            out[i+#y] = carry\n        end\n        local text = {}\n        for i = #out, 1, -1 do text[#text+1] = string.format('%06d', out[i]) end\n        return trim(table.concat(text))\n    end\n\n    local function divide(a, b, fractional)\n        if b == '0' then error('division by zero') end\n        local multiples = {[0] = '0', b}\n        for n = 2, 9 do multiples[n] = combine(multiples[n-1], b, 1) end\n        local rem, out = '0', {}\n        local function step(d)\n            rem = trim(rem .. d)\n            local n = 9\n            while cmp(rem, multiples[n]) < 0 do n = n-1 end\n            if n > 0 then rem = combine(rem, multiples[n], -1) end\n            out[#out+1] = string.char(48+n)\n        end\n        for p = 1, #a do step(a:sub(p,p)) end\n        local q = trim(table.concat(out))\n        if not fractional or rem == '0' then return q, rem, 0 end\n\n        -- A terminating reduced denominator divides 10^k for k <= log2(b).\n        -- Continue far enough to distinguish it from a repeating quotient.\n        local limit = math.max(4*#b, #b+34)\n        out = {}\n        while rem ~= '0' and #out < limit do step('0') end\n        local frac = table.concat(out)\n        if rem ~= '0' then\n            if #q > 34 then return pad(q:sub(1,34), #q-34), rem, 0 end\n            local places = q == '0' and frac:find('[^0]')+33 or 34-#q\n            frac = frac:sub(1, places)\n        end\n        return q .. frac, rem, #frac\n    end\n\n    local function power(x, sign, exponent, scale)\n        if scale ~= 0 then error('expected integer exponent') end\n        if exponent == '0' then return 1 end\n        if R.compare(x, 0) == 0 then\n            if sign < 0 then error('division by zero') end\n            return 0\n        end\n        if R.compare(x, 1) == 0 then return 1 end\n        if R.compare(x, -1) == 0 then return exponent:byte(-1)%2 == 0 and 1 or -1 end\n        local n = tonumber(exponent)\n        if n > 9007199254740991 then error('power exponent out of range') end\n        local result = 1\n        while n > 0 do\n            if n%2 == 1 then result = R.arith('*', result, x) end\n            n = math.floor(n/2)\n            if n > 0 then x = R.arith('*', x, x) end\n        end\n        if sign < 0 then return R.arith('/', 1, result) end\n        return result\n    end\n\n    function R.arith(op, x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if op == '*' then return make(s*t, mul(a,b), i+j) end\n        if op == '^' or op == '**' then return power(x, t, b, j) end\n        local k\n        a, b, k = align(a, i, b, j)\n        if op == '+' or op == '-' then\n            if op == '-' then t = -t end\n            if s == t then return make(s, combine(a,b,1), k) end\n            if cmp(a,b) < 0 then return make(t, combine(b,a,-1), k) end\n            return make(s, combine(a,b,-1), k)\n        end\n        if op == '/' or op == '//' or op == '%' then\n            local q, r, places = divide(a, b, op == '/')\n            if op == '/' then return make(s*t, q, places) end\n            if s ~= t and r ~= '0' then\n                q, r = combine(q,'1',1), combine(b,r,-1)\n            end\n            if op == '%' then return make(t, r, k) end\n            return make(s*t, q, 0)\n        end\n        error('unknown arithmetic operator: ' .. tostring(op))\n    end\n\n    function R.abs(x)\n        if R.compare(x,0) < 0 then return R.neg(x) end\n        return x\n    end\n    function R.min(x,y)\n        if R.compare(x,y) <= 0 then return x end\n        return y\n    end\n    function R.max(x,y)\n        if R.compare(x,y) >= 0 then return x end\n        return y\n    end\n    function R.clamp(x,lo,hi)\n        assert(R.compare(lo,hi) <= 0,'clamp bounds reversed')\n        if R.compare(x,lo) < 0 then return lo end\n        if R.compare(x,hi) > 0 then return hi end\n        return x\n    end\n    function R.floor(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s < 0 and -1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s < 0 and frac:find('[^0]') then return R.arith('-',v,1) end\n        return v\n    end\n    function R.ceil(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s > 0 and 1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s > 0 and frac:find('[^0]') then return R.arith('+',v,1) end\n        return v\n    end\n    function R.round(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        local whole = #a > k and a:sub(1,#a-k) or '0'\n        local frac = #a > k and a:sub(#a-k+1) or string.rep('0',k-#a)..a\n        local v = make(1,whole,0)\n        if frac:byte(1) >= 53 then v = R.arith('+',v,1) end\n        if s < 0 then return R.neg(v) end\n        return v\n    end\n    function R.gcd(a,b)\n        local _,_,ka = parts(a); local _,_,kb = parts(b)\n        assert(ka == 0 and kb == 0,'gcd expects integers')\n        local x,y = R.abs(a),R.abs(b)\n        while R.compare(y,0) ~= 0 do\n            local r = R.arith('%',x,y)\n            x,y = y,R.abs(r)\n        end\n        return x\n    end\n    function R.divmod(a,b)\n        return R.tuple(R.arith('//',a,b), R.arith('%',a,b))\n    end\n    function R.sqrt(x)\n        if R.compare(x,0) < 0 then error('sqrt of negative number') end\n        if R.compare(x,0) == 0 then return 0 end\n        local approx = tonumber(R.numberKey(x))\n        if not approx or approx == math.huge then error('number out of range for sqrt') end\n        local y = R.num(string.format('%.17g',math.sqrt(approx)))\n        for _=1,8 do y = R.arith('/',R.arith('+',y,R.arith('/',x,y)),2) end\n        return y\n    end\n    function R.pow(x,y) return R.arith('^',x,y) end\n    function R.parse_int(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?%d+$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.parse_decimal(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?[%d%.]+[eE]?[+-]?%d*$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.random() return math.random() end\n    function R.random_int(lo,hi)\n        local a,b = tonumber(R.numberKey(lo)),tonumber(R.numberKey(hi))\n        assert(a and b and a <= b,'invalid random range')\n        return math.random(a,b)\n    end\n    function R.random_seed(seed)\n        math.randomseed(tonumber(R.numberKey(seed)))\n        return R.None\n    end\n\n    mt.__tostring, mt.__unm = R.numberKey, R.neg\n    mt.__eq = function(a,b) return R.compare(a,b) == 0 end\n    mt.__lt = function(a,b) return R.compare(a,b) < 0 end\n    mt.__le = function(a,b) return R.compare(a,b) <= 0 end\n    for name, op in pairs({__add='+', __sub='-', __mul='*', __div='/', __idiv='//', __mod='%', __pow='^'}) do\n        mt[name] = function(a,b) return R.arith(op,a,b) end\n    end\nend\n\ndo\nlocal unpack = table.unpack or unpack\nlocal spread, kw, named = {}, {}, {}\nfunction R.spread(list) return setmetatable({list}, spread) end\nfunction R.kw(map) return setmetatable({map}, kw) end\nfunction R.named(name,value) return setmetatable({name,value}, named) end\n\nfunction R.args(...)\n    local a,k = R.list(), R.map('',{})\n    local function keyword(name,value)\n        assert(type(name)=='string', 'expected string keyword')\n        assert(R.get(k,name)==nil, 'duplicate keyword: '..name)\n        R.set(k,name,value)\n    end\n    for i=1,select('#',...) do\n        local v = select(i,...)\n        local marker = getmetatable(v)\n        if marker==spread then\n            assert(R.is(v[1],'List') or R.is(v[1],'Tuple'), 'expected list to spread')\n            for _,x in ipairs(v[1]) do a[#a+1]=x end\n        elseif marker==kw then\n            assert(type(v[1])=='table' and v[1].entries, 'expected keyword map')\n            for _,e in ipairs(v[1].order) do keyword(e.key,e.value) end\n        elseif marker==named then\n            keyword(v[1],v[2])\n        else\n            assert(v~=nil, 'use None instead of nil')\n            a[#a+1]=v\n        end\n    end\n    return a,k\nend\n\n-- Keep keywords marked so forwarding through a vararg wrapper is lossless.\nfunction R.call(fn,...)\n    for i=1,select('#',...) do\n        local marker = getmetatable((select(i,...)))\n        if marker==spread or marker==kw or marker==named then\n            local a,k = R.args(...)\n            if #k.order>0 then a[#a+1]=R.kw(k) end\n            return fn(unpack(a))\n        end\n    end\n    return fn(...)\nend\n\nlocal callable = {__call=function(self,...) return R.call(self.fn,...) end}\nlocal nameKey,docKey,wrappedKey = R.atom('name'),R.atom('doc'),R.atom('wrapped')\nfunction R.fn(name,fn,doc)\n    return setmetatable({kind='Fn',fn=R.catch(fn),[nameKey]=name,[docKey]=doc or R.None,[wrappedKey]=R.None}, callable)\nend\nR.FunTools = {__module=true}\nfunction R.FunTools.wraps(original)\n    return function(wrapper)\n        if type(wrapper)=='function' then wrapper=R.fn(original[nameKey],wrapper) end\n        wrapper[nameKey],wrapper[docKey],wrapper[wrappedKey] = original[nameKey],original[docKey],original\n        return wrapper\n    end\nend\nfunction R.field(v,name)\n    if v.__module then\n        assert(v[name]~=nil,'unknown field: '..name)\n        return v[name]\n    end\n    return R.get(v,R.atom(name))\nend\nfunction R.dot(receiver,name,fallback,...)\n    if receiver==R.C then return R.call(R.C[name],...) end\n    if type(receiver)=='table' and receiver.__module then\n        assert(name:sub(1,1)~='_', 'private module field: '..name)\n        local field = R.get(receiver,name)\n        assert(field~=nil, 'unknown module field: '..name)\n        return R.call(field,...)\n    end\n    if type(receiver)=='table' and (receiver.entries or receiver.kind=='Fn') then\n        local field=R.get(receiver,R.atom(name))\n        if field~=nil then return R.call(field,...) end\n    end\n    return R.call(fallback,receiver,...)\nend\n\nlocal function kind(v)\n    if R.numeric(v) then return 'Num' end\n    local t = type(v)\n    if t=='table' then return rawget(v,'kind') or t end\n    if t=='string' then return 'Str' end\n    if t=='boolean' then return 'Bool' end\n    if t=='function' then return 'Fn' end\n    return t\nend\n\n-- Split only outside nested generic arguments.\nlocal function split(s,sep)\n    local parts,start,depth = {},1,0\n    for i=1,#s do\n        local c=s:sub(i,i)\n        if c=='[' or c=='<' or c=='{' then depth=depth+1\n        elseif c==']' or c=='>' or c=='}' then depth=depth-1\n        elseif depth==0 and c==sep then\n            parts[#parts+1]=s:sub(start,i-1)\n            start=i+1\n        end\n    end\n    parts[#parts+1]=s:sub(start)\n    return parts\nend\nlocal function isChar(v)\n    return type(v)=='string' and v:match('^[%z\\1-\\127\\194-\\244][\\128-\\191]*$')~=nil\nend\nlocal function dynamicType(v)\n    local t=kind(v)\n    if t=='Num' then return R.numberKey(v):find('%.') and 'Decimal' or 'Int' end\n    if t=='Str' and isChar(v) then return 'Char' end\n    return t\nend\nlocal function matches(v,s,G)\n    local union=split(s,'|')\n    if #union>1 then\n        -- Only commit bindings from a successful alternative.\n        for _,alt in ipairs(union) do\n            local trial=setmetatable({}, {__index=G})\n            if matches(v,alt,trial) then\n                for name,t in pairs(trial) do G[name]=t end\n                return true\n            end\n        end\n        return false\n    end\n    local record,keys=s:match('^([%w_]+)%%{(.*)}$')\n    if record then\n        if kind(v)~=record or type(v)~='table' or not v.entries then return false end\n        local required,extras={},{}\n        for k in keys:gmatch('[^,]+') do\n            local prefix=k:sub(1,1)\n            if prefix==\"'\" then extras[#extras+1]=k\n            else\n                local key\n                if prefix=='@' then key=R.atom(k:sub(2))\n                else key=k:sub(2):gsub('..',function(pair) return string.char(tonumber(pair,16)) end) end\n                if R.get(v,key)==nil then return false end\n                required[key]=true\n            end\n        end\n        if #extras==0 then return true end\n        local function accepts(extra,t)\n            local g=G[extra]\n            if g==nil then return true end\n            if type(g)=='string' then return g==t end\n            if type(g)=='table' then return g[t]==true end\n            return false\n        end\n        local function repr(key)\n            if type(key)=='string' then return 's'..key end\n            if R.numeric(key) then return 'n'..R.numberKey(key) end\n            if type(key)=='table' and key.kind=='Atom' then return 'a'..key.name end\n            return type(key)..R.str(key)\n        end\n        local available={}\n        for _,e in ipairs(v.order) do\n            if not required[e.key] then\n                available[#available+1]={key=e.key,type=dynamicType(e.key)}\n            end\n        end\n        table.sort(available,function(a,b)\n            if a.type~=b.type then return a.type<b.type end\n            return repr(a.key)<repr(b.key)\n        end)\n        local assignment,used,results={},{},{}\n        local found=false\n        local function search(pos)\n            if pos>#extras then\n                found=true\n                for i,extra in ipairs(extras) do\n                    local set=results[extra]\n                    if not set then set={}; results[extra]=set end\n                    set[assignment[i]]=true\n                end\n                return\n            end\n            local extra=extras[pos]\n            for idx,cand in ipairs(available) do\n                if not used[idx] and accepts(extra,cand.type) then\n                    used[idx]=true\n                    assignment[pos]=cand.type\n                    search(pos+1)\n                    used[idx]=false\n                    assignment[pos]=nil\n                end\n            end\n        end\n        search(1)\n        if not found then return false end\n        for extra,set in pairs(results) do G[extra]=set end\n        return true\n    end\n    local base,args=s:match('^([%w_]+)%[(.*)%]$')\n    if not base then base,args=s:match('^([%w_]+)<(.*)>$') end\n    if not base then base,args=s:match(\"^([%w_]+)('[%w_]+)$\") end\n    base=base or s\n    if base=='Any' then return true end\n    if base:sub(1,1)==\"'\" then\n        local t=dynamicType(v)\n        if type(G[base])=='table' then\n            if not G[base][t] then return false end\n            G[base]=t\n            return true\n        end\n        if G[base] then return G[base]==t end\n        G[base]=t\n        return true\n    end\n    if base=='Option' then return v==R.None or (R.is(v,'Some',1) and (not args or matches(v[1],args,G))) end\n    if base=='Result' then return R.is(v,'Ok',1) or R.is(v,'Err',1) end\n    if base=='Decimal' then return R.numeric(v) end\n    if base=='Char' then return isChar(v) end\n    if base=='Number' then return R.numeric(v) end\n    if base=='Int' then return R.numeric(v) and not R.numberKey(v):find('%.') end\n    if kind(v)~=base then return false end\n    if not args then return true end\n    local types=split(args,',')\n    if base=='List' then\n        if #types~=1 then return false end\n        for _,x in ipairs(v) do if not matches(x,types[1],G) then return false end end\n    elseif base=='Map' then\n        if #types~=2 then return false end\n        for _,e in ipairs(v.order) do\n            if not matches(e.key,types[1],G) or not matches(e.value,types[2],G) then return false end\n        end\n    elseif base=='Tuple' then\n        if #types~=#v then return false end\n        for i,t in ipairs(types) do if not matches(v[i],t,G) then return false end end\n    end\n    return true\nend\nfunction R.typed(value,s,G,label)\n    assert(matches(value,(s:gsub('%s+','')),G or {}), 'expected '..(label or s)..', got '..kind(value))\n    return value\nend\nR.listAssign = R.assign\nfunction R.assign(old,new)\n    assert(kind(old)==kind(new), 'cannot assign '..kind(new)..' to '..kind(old))\n    return new\nend\n\nR.ops = {}\nlocal active = setmetatable({}, {__mode='k'})\nfunction R.bin(op,a,b)\n    local fn=R.ops[op]\n    if fn then\n        -- Re-entering the same operator from its overload uses the built-in.\n        local thread=coroutine.running() or R\n        local busy=active[thread] or {}\n        if not busy[op] then\n            active[thread],busy[op]=busy,true\n            local ok,result=pcall(R.call,fn,a,b)\n            busy[op]=nil\n            if not ok then error(result,0) end\n            return result\n        end\n    end\n    if op=='in' then return R.contains(b,a) end\n        if op=='is' then return rawequal(a,b) end\n        if op=='==' then return R.eq(a,b) end\n    if op=='!=' or op=='~=' then return not R.eq(a,b) end\n    local cmp\n    if R.numeric(a) and R.numeric(b) then\n        if op~='<' and op~='>' and op~='<=' and op~='>=' then return R.arith(op,a,b) end\n        cmp=R.compare(a,b)\n    elseif type(a)=='string' and type(b)=='string' then\n        if op=='+' or op=='..' then return a..b end\n        if op=='/' then\n            if a=='' then return b end\n            return (a:gsub('/+$',''))..'/'..(b:gsub('^/+',''))\n        end\n        cmp=a==b and 0 or (a<b and -1 or 1)\n    end\n    if cmp then\n        if op=='<' then return cmp<0 end\n        if op=='>' then return cmp>0 end\n        if op=='<=' then return cmp<=0 end\n        if op=='>=' then return cmp>=0 end\n    end\n    error('unsupported operator: '..kind(a)..' '..op..' '..kind(b))\nend\n\n-- ",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"?"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," raises an unwind marker that R.catch turns into an early return from\n-- the innermost R.fn call. This keeps ? usable inside short-circuit\n-- expressions, arguments, closures and if-expressions.\nlocal unwind = {}\nfunction R.propagate(v)\n    if R.is(v,'Err') or v==R.None then\n        error({[unwind]=true,value=v},0)\n    end\n    assert(R.is(v,'Ok',1) or R.is(v,'Some',1),'expected Result or Option')\n    return v[1]\nend\nfunction R.catch(fn)\n    return function(...)\n        local ok,value=pcall(fn,...)\n        if ok then return value end\n        if type(value)=='table' and value[unwind] then return value.value end\n        error(value,0)\n    end\nend\nend\n\n-- Higher-level pure Lua standard library used by the implicit Prelude.\ndo\nlocal task_join = R.join\nlocal function kind(v) return type(v)=='table' and v.kind or nil end\nlocal function is_some(v) return R.is(v,'Some',1) end\nlocal function is_ok(v) return R.is(v,'Ok',1) end\nlocal function is_err(v) return R.is(v,'Err',1) end\nlocal function present(v) return is_some(v) or is_ok(v) end\nlocal function message(v)\n    if type(v)=='string' then return v end\n    return R.str(v)\nend\nlocal function order(a,b)\n    if R.numeric(a) and R.numeric(b) then return R.compare(a,b) end\n    if a < b then return -1 end\n    if a > b then return 1 end\n    return 0\nend\nlocal function utf8chars(s)\n    local out = {}\n    local i,n = 1,#s\n    while i <= n do\n        local b = s:byte(i)\n        local width = 1\n        if b >= 240 then width = 4 elseif b >= 224 then width = 3 elseif b >= 192 then width = 2 end\n        if i + width - 1 > n then width = 1 end\n        out[#out+1] = s:sub(i,i+width-1)\n        i = i + width\n    end\n    return out\nend\n\n-- ---- strings ----\nfunction R.split(text, separator)\n    assert(type(text)=='string' and type(separator)=='string','split expects strings')\n    local out = R.list()\n    if separator == '' then\n        out = utf8chars(text)\n        return out\n    end\n    local pos = 1\n    while true do\n        local first,last = text:find(separator,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        pos = last + 1\n    end\n    return out\nend\nfunction R.join(items, separator)\n    if separator == nil then return task_join(items) end\n    assert(type(separator)=='string','join separator must be a string')\n    local parts = {}\n    local i = 0\n    for value in R.iter(items) do\n        i = i + 1\n        parts[i] = type(value)=='string' and value or R.str(value)\n    end\n    return table.concat(parts,separator)\nend\nfunction R.lower(text)\n    assert(type(text)=='string','lower expects a string')\n    return string.lower(text)\nend\nfunction R.upper(text)\n    assert(type(text)=='string','upper expects a string')\n    return string.upper(text)\nend\nfunction R.trim(text)\n    assert(type(text)=='string','trim expects a string')\n    return (text:gsub('^%s+',''):gsub('%s+$',''))\nend\nfunction R.trim_start(text)\n    assert(type(text)=='string','trim_start expects a string')\n    return (text:gsub('^%s+',''))\nend\nfunction R.trim_end(text)\n    assert(type(text)=='string','trim_end expects a string')\n    return (text:gsub('%s+$',''))\nend\nfunction R.starts_with(text,prefix)\n    assert(type(text)=='string' and type(prefix)=='string','starts_with expects strings')\n    return text:sub(1,#prefix) == prefix\nend\nfunction R.ends_with(text,suffix)\n    assert(type(text)=='string' and type(suffix)=='string','ends_with expects strings')\n    return suffix == '' or text:sub(#text-#suffix+1) == suffix\nend\nfunction R.replace(text,old,new)\n    assert(type(text)=='string' and type(old)=='string' and type(new)=='string','replace expects strings')\n    if old == '' then return text end\n    local out,pos = {},1\n    while true do\n        local first,last = text:find(old,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        out[#out+1] = new\n        pos = last + 1\n    end\n    return table.concat(out)\nend\nfunction R.utf8_len(text)\n    assert(type(text)=='string','utf8_len expects a string')\n    return #utf8chars(text)\nend\nfunction R.utf8_chars(text)\n    assert(type(text)=='string','utf8_chars expects a string')\n    local out = R.list()\n    for _,ch in ipairs(utf8chars(text)) do out[#out+1] = ch end\n    return out\nend\nfunction R.utf8_slice(text,first,last)\n    assert(type(text)=='string','utf8_slice expects a string')\n    local chars = utf8chars(text)\n    local i = first and tonumber(R.numberKey(first)) or 0\n    local j = last and tonumber(R.numberKey(last)) or #chars\n    assert(i >= 0 and j >= i and j <= #chars,'utf8_slice out of bounds')\n    local out = {}\n    for p=i+1,j do out[#out+1] = chars[p] end\n    return table.concat(out)\nend\n\n-- ---- Option and Result ----\nfunction R.is_some(v) return is_some(v) end\nfunction R.is_none(v) return v == R.None end\nfunction R.is_ok(v) return is_ok(v) end\nfunction R.is_err(v) return is_err(v) end\nfunction R.ok(v)\n    if is_ok(v) then return R.Some(v[1]) end\n    if is_err(v) then return R.None end\n    if v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.err(v)\n    if is_err(v) then return R.Some(v[1]) end\n    if is_ok(v) then return R.None end\n    error('expected Result')\nend\nfunction R.unwrap(v)\n    if present(v) then return v[1] end\n    if v == R.None then error('called unwrap on None') end\n    if is_err(v) then error('called unwrap on Err: '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.unwrap_err(v)\n    if is_err(v) then return v[1] end\n    if is_ok(v) then error('called unwrap_err on Ok: '..R.str(v[1])) end\n    error('expected Result')\nend\nfunction R.expect(v,text)\n    if present(v) then return v[1] end\n    local msg = message(text)\n    if v == R.None then error(msg..': None') end\n    if is_err(v) then error(msg..': '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.expect_err(v,text)\n    if is_err(v) then return v[1] end\n    local msg = message(text)\n    if is_ok(v) then error(msg..': Ok('..R.str(v[1])..')') end\n    error('expected Result')\nend\nfunction R.unwrap_or(v,fallback)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.unwrap_or_else(v,fn)\n    if present(v) then return v[1] end\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.map_err(v,fn)\n    if is_err(v) then return R.Err(fn(v[1])) end\n    if is_ok(v) or v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.and_then(v,fn)\n    if v == R.None or is_err(v) then return v end\n    if present(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.or_else(v,fn)\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    if present(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.option_or(v,fallback)\n    if present(v) then return v end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.ok_or(v,err)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(err) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.ok_or_else(v,fn)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(fn()) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.is_some_and(v,predicate)\n    if not is_some(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.is_ok_and(v,predicate)\n    if not is_ok(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.inspect(v,fn)\n    if present(v) then fn(v[1]) end\n    return v\nend\nfunction R.map_or(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.map_or_else(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None then return fallback() end\n    if is_err(v) then return fallback(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.flatten(v)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return v end\n    error('expected Option or Result')\nend\n\n-- ---- collections ----\nfunction R.flat_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        for nested in R.iter(fn(value)) do out[#out+1] = nested end\n    end\n    return out\nend\nfunction R.filter_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        local mapped = fn(value)\n        if is_some(mapped) then out[#out+1] = mapped[1] end\n    end\n    return out\nend\nfunction R.partition(items,predicate)\n    local yes,no = R.list(),R.list()\n    for value in R.iter(items) do\n        if predicate(value) then yes[#yes+1] = value else no[#no+1] = value end\n    end\n    return R.tuple(yes,no)\nend\nfunction R.group_by(items,keyfn)\n    local out = R.map('',{})\n    for value in R.iter(items) do\n        local key = keyfn(value)\n        local bucket = R.get(out,key)\n        if bucket == nil then bucket = R.list(); R.set(out,key,bucket) end\n        bucket[#bucket+1] = value\n    end\n    return out\nend\nfunction R.unique(items)\n    local out = R.list()\n    for value in R.iter(items) do\n        local exists = false\n        for _,seen in ipairs(out) do if R.eq(seen,value) then exists = true; break end end\n        if not exists then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.take(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'take count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then break end\n        out[#out+1] = value; i = i + 1\n    end\n    return out\nend\nfunction R.skip(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'skip count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then out[#out+1] = value end\n        i = i + 1\n    end\n    return out\nend\nfunction R.take_while(items,predicate)\n    local out = R.list()\n    for value in R.iter(items) do\n        if not predicate(value) then break end\n        out[#out+1] = value\n    end\n    return out\nend\nfunction R.skip_while(items,predicate)\n    local out, keeping = R.list(),false\n    for value in R.iter(items) do\n        if not keeping and not predicate(value) then keeping = true end\n        if keeping then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.min_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) < 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.max_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) > 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.sort_by(items,keyfn)\n    local out = R.collect(items)\n    local keyed = {}\n    for i,value in ipairs(out) do keyed[i] = {value=value, key=keyfn(value), index=i} end\n    table.sort(keyed,function(a,b)\n        local c = order(a.key,b.key)\n        if c ~= 0 then return c < 0 end\n        return a.index < b.index\n    end)\n    for i,item in ipairs(keyed) do out[i] = item.value end\n    return out\nend\nfunction R.index_of(items,value) return R.find(items,value) end\nfunction R.sum_by(items,fn)\n    local sum = 0\n    for value in R.iter(items) do sum = R.arith('+',sum,fn(value)) end\n    return sum\nend\n\n-- ---- maps ----\nfunction R.entries(m)\n    assert(type(m)=='table' and m.entries,'entries expects a Map')\n    local out = R.list()\n    for tuple in R.iter(m) do out[#out+1] = tuple end\n    return out\nend\nfunction R.has_key(m,key)\n    assert(type(m)=='table' and m.entries,'has_key expects a Map')\n    return R.get(m,key) ~= nil\nend\nfunction R.get_or(m,key,fallback)\n    local value = R.get(m,key)\n    if value == nil then return fallback end\n    return value\nend\nfunction R.merge(a,b)\n    assert(type(a)=='table' and a.entries and type(b)=='table' and b.entries,'merge expects Maps')\n    local name = a.kind == 'Map' and '' or a.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(a.order) do R.set(out,e.key,e.value) end\n    for _,e in ipairs(b.order) do R.set(out,e.key,e.value) end\n    return out\nend\nfunction R.map_values(m,fn)\n    assert(type(m)=='table' and m.entries,'map_values expects a Map')\n    local name = m.kind == 'Map' and '' or m.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(m.order) do R.set(out,e.key,fn(e.value)) end\n    return out\nend\nfunction R.put(m,key,value)\n    assert(type(m)=='table' and m.entries,'put expects a Map')\n    R.set(m,key,value)\n    return m\nend\nfunction R.update(m,key,fn)\n    assert(type(m)=='table' and m.entries,'update expects a Map')\n    local current = R.get(m,key)\n    if current == nil then return m end\n    R.set(m,key,fn(current))\n    return m\nend\n\n-- ---- files, environment and paths ----\nlocal function io_available() return type(io)=='table' and io.open ~= nil end\nfunction R.cli_args()\n    local out = R.list()\n    if type(arg) ~= 'table' then return out end\n    local n = 0\n    for k in pairs(arg) do if type(k)=='number' and k > n then n = k end end\n    for i=1,n do out[#out+1] = tostring(arg[i]) end\n    return out\nend\nfunction R.env(name)\n    assert(type(name)=='string','env expects a variable name')\n    local ok,value = pcall(function() return os.getenv(name) end)\n    if not ok or value == nil then return R.None end\n    return R.Some(value)\nend\nfunction R.read_file(path)\n    assert(type(path)=='string','read_file expects a path')\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'rb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local data = f:read('*a')\n    f:close()\n    if data == nil then return R.Err('cannot read file') end\n    return R.Ok(data)\nend\nfunction R.write_file(path,data)\n    assert(type(path)=='string','write_file expects a path')\n    if type(data) ~= 'string' then data = R.str(data) end\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'wb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local ok,writeErr = f:write(data)\n    f:close()\n    if not ok then return R.Err(writeErr or 'cannot write file') end\n    return R.Ok(true)\nend\nfunction R.read_stdin()\n    if type(io) ~= 'table' or io.read == nil then return R.Err('io library unavailable') end\n    local data = io.read('*a')\n    if data == nil then return R.Err('cannot read stdin') end\n    return R.Ok(data)\nend\nfunction R.exit(code)\n    local n = code and tonumber(R.numberKey(code)) or 0\n    if os and os.exit then os.exit(n) end\n    return R.None\nend\nfunction R.path_join(a,b)\n    assert(type(a)=='string' and type(b)=='string','path_join expects strings')\n    if b:sub(1,1) == '/' or a == '' then return b end\n    if b == '' then return a end\n    if a:sub(-1) == '/' then return a..b end\n    return a..'/'..b\nend\nfunction R.path_dirname(path)\n    assert(type(path)=='string','path_dirname expects a string')\n    local trimmed = path:gsub('/+$','')\n    local i = trimmed:match('^.*()/')\n    if not i then return '.' end\n    if i == 1 then return '/' end\n    return trimmed:sub(1,i-1)\nend\nfunction R.path_basename(path)\n    assert(type(path)=='string','path_basename expects a string')\n    local trimmed = path:gsub('/+$','')\n    return trimmed:match('([^/]*)$') or ''\nend\nfunction R.path_ext(path)\n    assert(type(path)=='string','path_ext expects a string')\n    local base = path:match('([^/]*)$') or ''\n    local dot = base:match('()%.')\n    while dot do\n        local nextDot = base:match('()%.',dot+1)\n        if not nextDot then break end\n        dot = nextDot\n    end\n    if not dot or dot == 1 then return '' end\n    return base:sub(dot)\nend\nlocal function shell_quote(s)\n    return \"'\" .. tostring(s):gsub(\"'\", \"'\\\\''\") .. \"'\"\nend\nlocal function shell_ok(cmd)\n    local ok = os.execute(cmd)\n    return ok == true or ok == 0\nend\nfunction R.cwd()\n    local ok, value = pcall(function() return os.getenv('PWD') end)\n    if ok and type(value) == 'string' and value ~= '' then return value end\n    return '.'\nend\nfunction R.path_exists(path)\n    assert(type(path)=='string','path_exists expects a string')\n    local f = io.open(path,'rb')\n    if f then f:close(); return true end\n    return shell_ok('test -e ' .. shell_quote(path))\nend\nfunction R.make_dir(path)\n    assert(type(path)=='string','make_dir expects a string')\n    if path == '' then return false end\n    return shell_ok('mkdir -p -- ' .. shell_quote(path))\nend\nfunction R.remove_tree(path)\n    assert(type(path)=='string','remove_tree expects a string')\n    if path == '' or path == '/' then return false end\n    return shell_ok('rm -rf -- ' .. shell_quote(path))\nend\nfunction R.list_dir(path)\n    assert(type(path)=='string','list_dir expects a string')\n    local out = R.list()\n    local p = io.popen('find ' .. shell_quote(path) .. \" -mindepth 1 -maxdepth 1 -printf '%f\\\\n' 2>/dev/null\")\n    if not p then return out end\n    local names = {}\n    for line in p:lines() do names[#names+1] = line end\n    p:close()\n    table.sort(names)\n    for i=1,#names do out[i] = names[i] end\n    return out\nend\nfunction R.copy_file(src,dst)\n    assert(type(src)=='string' and type(dst)=='string','copy_file expects paths')\n    local input = io.open(src,'rb')\n    if not input then return R.Err('cannot open ' .. src) end\n    local data = input:read('*a')\n    input:close()\n    return R.write_file(dst, data)\nend\nfunction R.shell_quote(s)\n    return \"'\" .. tostring(s):gsub(\"'\", \"'\\\\''\") .. \"'\"\nend\nfunction R.run_command(cmd)\n    assert(type(cmd)=='string','run_command expects a string')\n    local marker = '__SIMP_RC__'\n    local p = io.popen('(' .. cmd .. ') 2>&1; printf \"\\\\n' .. marker .. '%s\\\\n\" \"$?\"')\n    if not p then return R.list(-1, '') end\n    local lines = {}\n    for line in p:lines() do lines[#lines+1] = line end\n    p:close()\n    local text = table.concat(lines, '\\n')\n    local idx = text:match('()\\n' .. marker .. '%d+\\n?$')\n    if not idx then return R.list(-1, text) end\n    local rc = tonumber(text:sub(idx + 1 + #marker):match('^(%d+)'))\n    return R.list(rc or -1, text:sub(1, idx - 1))\nend\nfunction R.sha256(text, raw)\n    assert(type(text) == 'string', 'sha256 expects a string')\n    local U = 4294967296\n    local function u32(x) return x % U end\n    local bitlib = rawget(_G, 'bit')\n    if not bitlib then\n        local ok, m = pcall(require, 'bit')\n        if ok then bitlib = m end\n    end\n    if not bitlib then bitlib = rawget(_G, 'bit32') end\n    local band, bor, bxor, bnot, rrot\n    if bitlib and bitlib.band then\n        band = function(a,b) return u32(bitlib.band(a,b)) end\n        bor = function(a,b) return u32(bitlib.bor(a,b)) end\n        bxor = function(a,b) return u32(bitlib.bxor(a,b)) end\n        bnot = function(a) return u32(bitlib.bnot(a)) end\n        if bitlib.ror then\n            rrot = function(x,n) return u32(bitlib.ror(x,n)) end\n        elseif bitlib.rrotate then\n            rrot = function(x,n) return u32(bitlib.rrotate(x,n)) end\n        else\n            local rshift, lshift = bitlib.rshift, bitlib.lshift\n            rrot = function(x,n)\n                n = n % 32\n                if n == 0 then return u32(x) end\n                return u32(bor(u32(rshift(x,n)), u32(lshift(x, 32 - n))))\n            end\n        end\n    else\n        band = function(a,b)\n            a, b = u32(a), u32(b)\n            local res, p = 0, 1\n            for _ = 1, 32 do\n                local aa, bb = a % 2, b % 2\n                if aa == 1 and bb == 1 then res = res + p end\n                a, b, p = (a - aa) / 2, (b - bb) / 2, p * 2\n            end\n            return res\n        end\n        bor = function(a,b)\n            a, b = u32(a), u32(b)\n            local res, p = 0, 1\n            for _ = 1, 32 do\n                local aa, bb = a % 2, b % 2\n                if aa == 1 or bb == 1 then res = res + p end\n                a, b, p = (a - aa) / 2, (b - bb) / 2, p * 2\n            end\n            return res\n        end\n        bxor = function(a,b)\n            a, b = u32(a), u32(b)\n            local res, p = 0, 1\n            for _ = 1, 32 do\n                local aa, bb = a % 2, b % 2\n                if aa ~= bb then res = res + p end\n                a, b, p = (a - aa) / 2, (b - bb) / 2, p * 2\n            end\n            return res\n        end\n        bnot = function(a) return U - 1 - u32(a) end\n        local function rshift(a,n) n = n % 32; return math.floor(u32(a) / 2^n) end\n        local function lshift(a,n) n = n % 32; return u32(u32(a) * 2^n) end\n        rrot = function(x,n)\n            n = n % 32\n            if n == 0 then return u32(x) end\n            return u32(rshift(x,n) + lshift(x, 32 - n))\n        end\n    end\n    local K = {\n        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,\n        0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,\n        0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,\n        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,\n        0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,\n        0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,\n        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,\n        0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,\n    }\n    local H = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19}\n    local msg = text\n    local bits = #msg * 8\n    msg = msg .. string.char(128)\n    local pad = (56 - (#msg % 64)) % 64\n    if pad > 0 then msg = msg .. string.rep(string.char(0), pad) end\n    local hi, lo = math.floor(bits / U), bits % U\n    for shift = 24, 0, -8 do msg = msg .. string.char(math.floor(hi / (2^shift)) % 256) end\n    for shift = 24, 0, -8 do msg = msg .. string.char(math.floor(lo / (2^shift)) % 256) end\n    local w = {}\n    for pos = 1, #msg, 64 do\n        local chunk = msg:sub(pos, pos + 63)\n        for i = 1, 16 do\n            local b1, b2, b3, b4 = chunk:byte((i-1)*4+1, (i-1)*4+4)\n            w[i] = ((b1*256 + b2)*256 + b3)*256 + b4\n        end\n        for i = 17, 64 do\n            local x, y = w[i-15], w[i-2]\n            local s0 = bxor(bxor(rrot(x,7), rrot(x,18)), math.floor(x / 8))\n            local s1 = bxor(bxor(rrot(y,17), rrot(y,19)), math.floor(y / 1024))\n            w[i] = (w[i-16] + s0 + w[i-7] + s1) % U\n        end\n        local a,b,c,d,e,f,g,h = H[1],H[2],H[3],H[4],H[5],H[6],H[7],H[8]\n        for i = 1, 64 do\n            local S1 = bxor(bxor(rrot(e,6), rrot(e,11)), rrot(e,25))\n            local ch = bxor(band(e,f), band(bnot(e),g))\n            local temp1 = (h + S1 + ch + K[i] + w[i]) % U\n            local S0 = bxor(bxor(rrot(a,2), rrot(a,13)), rrot(a,22))\n            local maj = bxor(bxor(band(a,b), band(a,c)), band(b,c))\n            local temp2 = (S0 + maj) % U\n            h, g, f, e = g, f, e, (d + temp1) % U\n            d, c, b, a = c, b, a, (temp1 + temp2) % U\n        end\n        H[1] = (H[1] + a) % U; H[2] = (H[2] + b) % U; H[3] = (H[3] + c) % U; H[4] = (H[4] + d) % U\n        H[5] = (H[5] + e) % U; H[6] = (H[6] + f) % U; H[7] = (H[7] + g) % U; H[8] = (H[8] + h) % U\n    end\n    if raw then\n        local bytes = {}\n        for i = 1, 8 do\n            local v = H[i]\n            bytes[i] = string.char(math.floor(v / 16777216) % 256, math.floor(v / 65536) % 256, math.floor(v / 256) % 256, v % 256)\n        end\n        return table.concat(bytes)\n    end\n    local out = {}\n    for i = 1, 8 do out[i] = string.format('%08x', H[i]) end\n    return table.concat(out)\nend\nend\n\n\ndo\nlocal unpack = table.unpack or unpack\nlocal function wrap(lib,name)\n    return function(...)\n        local fn=assert(lib and lib[name], 'Lua library function unavailable: '..name)\n        local args = {...}\n        for i=1,#args do\n            local v=args[i]\n            if type(v)=='table' and R.numeric(v) then\n                args[i]=tonumber(R.numberKey(v))\n            end\n        end\n        local result = fn(unpack(args))\n        if result == nil then return R.None end\n        return result\n    end\nend\nR.Lua = {__module=true}\nR.Lua.string={__module=true}\nR.Lua.string.len=wrap(string,\"len\")\nR.Lua.string.lower=wrap(string,\"lower\")\nR.Lua.string.upper=wrap(string,\"upper\")\nR.Lua.string.reverse=wrap(string,\"reverse\")\nR.Lua.string.sub=wrap(string,\"sub\")\nR.Lua.string.rep=wrap(string,\"rep\")\nR.Lua.string.char=wrap(string,\"char\")\nR.Lua.string.format=wrap(string,\"format\")\nR.Lua.string.find=wrap(string,\"find\")\nR.Lua.string.match=wrap(string,\"match\")\nR.Lua.string.gmatch=wrap(string,\"gmatch\")\nR.Lua.string.gsub=wrap(string,\"gsub\")\nR.Lua.string.byte=wrap(string,\"byte\")\nR.Lua.math={__module=true}\nR.Lua.math.abs=wrap(math,\"abs\")\nR.Lua.math.ceil=wrap(math,\"ceil\")\nR.Lua.math.floor=wrap(math,\"floor\")\nR.Lua.math.sqrt=wrap(math,\"sqrt\")\nR.Lua.math.exp=wrap(math,\"exp\")\nR.Lua.math.log=wrap(math,\"log\")\nR.Lua.math.sin=wrap(math,\"sin\")\nR.Lua.math.cos=wrap(math,\"cos\")\nR.Lua.math.tan=wrap(math,\"tan\")\nR.Lua.math.rad=wrap(math,\"rad\")\nR.Lua.math.deg=wrap(math,\"deg\")\nR.Lua.math.min=wrap(math,\"min\")\nR.Lua.math.max=wrap(math,\"max\")\nR.Lua.math.fmod=wrap(math,\"fmod\")\nR.Lua.math.modf=function(x) local a,c=math.modf(tonumber(R.numberKey(x)) or x); return R.tuple(a,c) end\nR.Lua.math.random=wrap(math,\"random\")\nR.Lua.math.randomseed=wrap(math,\"randomseed\")\nR.Lua.table={__module=true}\nR.Lua.table.concat=wrap(table,\"concat\")\nR.Lua.table.insert=wrap(table,\"insert\")\nR.Lua.table.remove=wrap(table,\"remove\")\nR.Lua.table.sort=wrap(table,\"sort\")\nR.Lua.table.pack=wrap(table,\"pack\")\nR.Lua.os={__module=true}\nR.Lua.os.clock=wrap(os,\"clock\")\nR.Lua.os.time=wrap(os,\"time\")\nR.Lua.os.date=wrap(os,\"date\")\nend\n\n\ndo\n-- R.typed asserts on mismatch and can return false on success.\nfunction R.patternTyped(v,t,G)\n    local ok = pcall(R.typed,v,t,G)\n    return ok\nend\nfunction R.patternShape(v,tag)\n    return not v.entries and (v.tag==true)==tag\nend\nfunction R.patternMap(v,name)\n    return type(v)=='table' and v.entries~=nil and (name=='' or R.is(v,name))\nend\nfunction R.patternList(v,n)\n    return R.is(v,'List') and R.len(v)>=n\nend\nfunction R.patternPrefix(v,p)\n    return type(v)=='string' and v:sub(1,#p)==p\nend\nfunction R.patternAfter(v,p)\n    return v:sub(#p+1)\nend\nfunction R.patternArgs(a,k,names,rest,kw)\n    if not rest and #a>#names then return false end\n    local used={}\n    local count=0\n    for i,name in ipairs(names) do\n        if i<=#a then\n            if name and R.get(k,name)~=nil then return false end\n        else\n            if not name or used[name] or R.get(k,name)==nil then return false end\n            used[name]=true\n            count=count+1\n        end\n    end\n    return kw or count==R.len(k)\nend\nfunction R.patternArg(a,k,i,name)\n    if i<#a then return R.get(a,i) end\n    return R.get(k,name)\nend\nfunction R.patternRest(a,n)\n    local t=R.list()\n    for i=n+1,#a do t[#t+1]=a[i] end\n    return t\nend\nfunction R.patternKeys(k,names)\n    local used,t={},R.map('',{})\n    for _,name in ipairs(names) do if name then used[name]=true end end\n    for _,e in ipairs(k.order) do\n        if not used[e.key] then R.set(t,e.key,e.value) end\n    end\n    return t\nend\nend\n\nlocal P = {}\nP[\"filter\"] = R.fn(\"filter\",assert(R[\"filter\"]),\"Keep the elements for which predicate returns true. Returns a new list in encounter order and leaves the input unchanged.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2, 3].filter(|n|{n > 1})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 3]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"map\"] = R.fn(\"map\",assert(R[\"transform\"]),\"Apply transform to each element and return the results in a new list.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2].map(|n|{n * 2})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 4]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"transform\"] = R.fn(\"transform\",assert(R[\"transform\"]),\"Apply a function to each element and collect the results in order.\")\nP[\"size\"] = R.fn(\"size\",assert(R[\"size\"]),\"Count the elements in a collection, entries in a map, or bytes in a string.\")\nP[\"len\"] = R.fn(\"len\",assert(R[\"len\"]),\"Return the number of elements, map entries, or string bytes.\")\nP[\"empty\"] = R.fn(\"empty\",assert(R[\"empty\"]),\"Return true if the collection has no elements.\")\nP[\"all\"] = R.fn(\"all\",assert(R[\"all\"]),\"Return true if every element satisfies predicate. An empty input returns true.\")\nP[\"any\"] = R.fn(\"any\",assert(R[\"any\"]),\"Return true as soon as an element satisfies predicate. An empty input returns false.\")\nP[\"for_each\"] = R.fn(\"for_each\",assert(R[\"for_each\"]),\"Call action once for each element in iteration order.\")\nP[\"sum\"] = R.fn(\"sum\",assert(R[\"sum\"]),\"Add all elements, starting from zero.\")\nP[\"reduce\"] = R.fn(\"reduce\",assert(R[\"reduce\"]),\"Combine elements from left to right. Without an initial value the first element becomes the accumulator.\")\nP[\"fold\"] = R.fn(\"fold\",assert(R[\"fold\"]),\"Start with initial and call combine(accumulator, element) for each element.\")\nP[\"collect\"] = R.fn(\"collect\",assert(R[\"collect\"]),\"Copy an iterable into a new list, consuming an iterator if supplied.\")\nP[\"enumerate\"] = R.fn(\"enumerate\",assert(R[\"enumerate\"]),\"Yield (index, element) pairs. The first index defaults to zero.\")\nP[\"range\"] = R.fn(\"range\",assert(R[\"range\"]),\"Yield numbers up to but excluding stop. Start defaults to zero and step to one. The step must be nonzero.\")\nP[\"zip\"] = R.fn(\"zip\",assert(R[\"zip\"]),\"Pair corresponding elements in order, stopping at the shorter input.\")\nP[\"keys\"] = R.fn(\"keys\",assert(R[\"keys\"]),\"Return the keys in insertion order.\")\nP[\"values\"] = R.fn(\"values\",assert(R[\"values\"]),\"Return the values in key insertion order.\")\nP[\"at\"] = R.fn(\"at\",assert(R[\"at\"]),\"Return the element at a zero-based index. An invalid index raises an error.\")\nP[\"front\"] = R.fn(\"front\",assert(R[\"front\"]),\"Return the first element. An empty list raises an error.\")\nP[\"back\"] = R.fn(\"back\",assert(R[\"back\"]),\"Return the last element. An empty list raises an error.\")\nP[\"capacity\"] = R.fn(\"capacity\",assert(R[\"capacity\"]),\"Return the logical capacity, which is at least the current size.\")\nP[\"reserve\"] = R.fn(\"reserve\",assert(R[\"reserve\"]),\"Raise the logical capacity to at least count without changing the size.\")\nP[\"shrink_to_fit\"] = R.fn(\"shrink_to_fit\",assert(R[\"shrink_to_fit\"]),\"Set the logical capacity to the current size and return the same list.\")\nP[\"insert\"] = R.fn(\"insert\",assert(R[\"insert\"]),\"Insert value before the zero-based index and return the modified list.\")\nP[\"push_back\"] = R.fn(\"push_back\",assert(R[\"push_back\"]),\"Append value in place and return the same list.\")\nP[\"push_front\"] = R.fn(\"push_front\",assert(R[\"push_front\"]),\"Insert value at the beginning and return the modified list.\")\nP[\"push\"] = R.fn(\"push\",assert(R[\"push_back\"]),\"Append value in place. Alias for push_back.\")\nP[\"append\"] = R.fn(\"append\",assert(R[\"push_back\"]),\"Append one value and return the modified list.\")\nP[\"emplace_back\"] = R.fn(\"emplace_back\",assert(R[\"push_back\"]),\"Append one value in place. Alias for push_back.\")\nP[\"remove\"] = R.fn(\"remove\",assert(R[\"remove\"]),\"Remove and return the element at a zero-based index.\")\nP[\"pop_back\"] = R.fn(\"pop_back\",assert(R[\"pop_back\"]),\"Remove and return the last element. An empty list raises an error.\")\nP[\"pop_front\"] = R.fn(\"pop_front\",assert(R[\"pop_front\"]),\"Remove and return the first element. An empty list raises an error.\")\nP[\"pop\"] = R.fn(\"pop\",assert(R[\"pop_back\"]),\"Remove and return the last element. Alias for pop_back.\")\nP[\"erase\"] = R.fn(\"erase\",assert(R[\"erase\"]),\"Remove a key or index, or erase the half-open interval [start, stop) in place.\")\nP[\"clear\"] = R.fn(\"clear\",assert(R[\"clear\"]),\"Remove all elements or entries and return the same collection.\")\nP[\"resize\"] = R.fn(\"resize\",assert(R[\"resize\"]),\"Change the list size in place. New positions hold fill, defaulting to None.\")\nP[\"extend\"] = R.fn(\"extend\",assert(R[\"extend\"]),\"Append every element of other and return the modified list.\")\nP[\"assign\"] = R.fn(\"assign\",assert(R[\"listAssign\"]),\"Replace the contents with elements from another iterable or count copies of value.\")\nP[\"slice\"] = R.fn(\"slice\",assert(R[\"slice\"]),\"Copy elements from start inclusive to stop exclusive. Omitted bounds default to zero and the list size.\")\nP[\"swap\"] = R.fn(\"swap\",assert(R[\"swap\"]),\"Exchange the contents of two lists or swap two indexed elements in place.\")\nP[\"reverse\"] = R.fn(\"reverse\",assert(R[\"reverse\"]),\"Reverse the list in place and return it.\")\nP[\"sort\"] = R.fn(\"sort\",assert(R[\"sort\"]),\"Sort the list in place. An optional comparator returns true when its first argument belongs before its second.\")\nP[\"sorted\"] = R.fn(\"sorted\",assert(R[\"sorted\"]),\"Return a sorted copy without changing the input. The optional comparator must not block.\")\nP[\"find_if\"] = R.fn(\"find_if\",assert(R[\"find_if\"]),\"Return the zero-based index of the first matching element, or -1 if none matches.\")\nP[\"find\"] = R.fn(\"find\",assert(R[\"find\"]),\"Return the first zero-based index of value, or -1 if absent.\")\nP[\"contains\"] = R.fn(\"contains\",assert(R[\"contains\"]),\"Test whether the collection contains value. For maps this tests key membership.\")\nP[\"count\"] = R.fn(\"count\",assert(R[\"count\"]),\"Count the elements equal to value.\")\nP[\"split\"] = R.fn(\"split\",assert(R[\"split\"]),\"Split text by a literal separator. An empty separator splits into UTF-8 characters.\")\nP[\"join\"] = R.fn(\"join\",assert(R[\"join\"]),\"Join values with a separator. With one task argument, wait for the spawned task.\")\nP[\"lower\"] = R.fn(\"lower\",assert(R[\"lower\"]),\"Convert ASCII letters to lowercase.\")\nP[\"upper\"] = R.fn(\"upper\",assert(R[\"upper\"]),\"Convert ASCII letters to uppercase.\")\nP[\"trim\"] = R.fn(\"trim\",assert(R[\"trim\"]),\"Remove leading and trailing whitespace.\")\nP[\"trim_start\"] = R.fn(\"trim_start\",assert(R[\"trim_start\"]),\"Remove leading whitespace.\")\nP[\"trim_end\"] = R.fn(\"trim_end\",assert(R[\"trim_end\"]),\"Remove trailing whitespace.\")\nP[\"starts_with\"] = R.fn(\"starts_with\",assert(R[\"starts_with\"]),\"Return true when text starts with prefix.\")\nP[\"ends_with\"] = R.fn(\"ends_with\",assert(R[\"ends_with\"]),\"Return true when text ends with suffix.\")\nP[\"replace\"] = R.fn(\"replace\",assert(R[\"replace\"]),\"Replace every plain occurrence of old with new.\")\nP[\"utf8_len\"] = R.fn(\"utf8_len\",assert(R[\"utf8_len\"]),\"Count Unicode code points in text.\")\nP[\"utf8_chars\"] = R.fn(\"utf8_chars\",assert(R[\"utf8_chars\"]),\"Split text into single UTF-8 characters.\")\nP[\"utf8_slice\"] = R.fn(\"utf8_slice\",assert(R[\"utf8_slice\"]),\"Extract a zero-based half-open slice by Unicode code points.\")\nP[\"is_some\"] = R.fn(\"is_some\",assert(R[\"is_some\"]),\"Return true when value is Some.\")\nP[\"is_none\"] = R.fn(\"is_none\",assert(R[\"is_none\"]),\"Return true when value is None.\")\nP[\"is_ok\"] = R.fn(\"is_ok\",assert(R[\"is_ok\"]),\"Return true when value is Ok.\")\nP[\"is_err\"] = R.fn(\"is_err\",assert(R[\"is_err\"]),\"Return true when value is Err.\")\nP[\"ok\"] = R.fn(\"ok\",assert(R[\"ok\"]),\"Convert a Result to Option: Ok(x) becomes Some(x), Err becomes None.\")\nP[\"err\"] = R.fn(\"err\",assert(R[\"err\"]),\"Convert a Result to Option: Err(e) becomes Some(e), Ok becomes None.\")\nP[\"unwrap\"] = R.fn(\"unwrap\",assert(R[\"unwrap\"]),\"Unwrap Ok or Some, raising an error for Err or None.\")\nP[\"unwrap_err\"] = R.fn(\"unwrap_err\",assert(R[\"unwrap_err\"]),\"Unwrap the error of Err, raising an error for Ok.\")\nP[\"expect\"] = R.fn(\"expect\",assert(R[\"expect\"]),\"Unwrap Ok or Some, raising message with the failing value otherwise.\")\nP[\"expect_err\"] = R.fn(\"expect_err\",assert(R[\"expect_err\"]),\"Unwrap Err, raising message with Ok otherwise.\")\nP[\"unwrap_or\"] = R.fn(\"unwrap_or\",assert(R[\"unwrap_or\"]),\"Return the contained value, or fallback for Err and None.\")\nP[\"unwrap_or_else\"] = R.fn(\"unwrap_or_else\",assert(R[\"unwrap_or_else\"]),\"Return the contained value, or call fallback lazily for Err or None.\")\nP[\"map_err\"] = R.fn(\"map_err\",assert(R[\"map_err\"]),\"Transform an Err value, leaving Ok and Option values unchanged.\")\nP[\"and_then\"] = R.fn(\"and_then\",assert(R[\"and_then\"]),\"Chain Option or Result computations without nested matching.\")\nP[\"or_else\"] = R.fn(\"or_else\",assert(R[\"or_else\"]),\"Return the value when present, otherwise call a fallback producing a value.\")\nP[\"or\"] = R.fn(\"or\",assert(R[\"option_or\"]),\"Return the value when present, otherwise return the fallback value.\")\nP[\"ok_or\"] = R.fn(\"ok_or\",assert(R[\"ok_or\"]),\"Convert None to Err(err) and Some(x) to Ok(x).\")\nP[\"ok_or_else\"] = R.fn(\"ok_or_else\",assert(R[\"ok_or_else\"]),\"Convert None to Err(fallback()) and Some(x) to Ok(x).\")\nP[\"is_some_and\"] = R.fn(\"is_some_and\",assert(R[\"is_some_and\"]),\"Return true when Some exists and satisfies predicate.\")\nP[\"is_ok_and\"] = R.fn(\"is_ok_and\",assert(R[\"is_ok_and\"]),\"Return true when Ok exists and satisfies predicate.\")\nP[\"inspect\"] = R.fn(\"inspect\",assert(R[\"inspect\"]),\"Call action on the contained value when present and return the original value.\")\nP[\"map_or\"] = R.fn(\"map_or\",assert(R[\"map_or\"]),\"Map or return a default value when Err or None.\")\nP[\"map_or_else\"] = R.fn(\"map_or_else\",assert(R[\"map_or_else\"]),\"Map or call a lazy default function when Err or None.\")\nP[\"flatten\"] = R.fn(\"flatten\",assert(R[\"flatten\"]),\"Flatten a nested Option or Result by one level.\")\nP[\"flat_map\"] = R.fn(\"flat_map\",assert(R[\"flat_map\"]),\"Map each element to an iterable and concatenate the results.\")\nP[\"filter_map\"] = R.fn(\"filter_map\",assert(R[\"filter_map\"]),\"Map elements and keep only Some results.\")\nP[\"partition\"] = R.fn(\"partition\",assert(R[\"partition\"]),\"Split elements into a tuple of passing and failing lists.\")\nP[\"group_by\"] = R.fn(\"group_by\",assert(R[\"group_by\"]),\"Group elements into a Map keyed by the result of key.\")\nP[\"unique\"] = R.fn(\"unique\",assert(R[\"unique\"]),\"Remove duplicate elements while preserving first occurrence order.\")\nP[\"take\"] = R.fn(\"take\",assert(R[\"take\"]),\"Return at most count elements from the front.\")\nP[\"skip\"] = R.fn(\"skip\",assert(R[\"skip\"]),\"Return elements after skipping the first count.\")\nP[\"take_while\"] = R.fn(\"take_while\",assert(R[\"take_while\"]),\"Take elements while predicate is true.\")\nP[\"skip_while\"] = R.fn(\"skip_while\",assert(R[\"skip_while\"]),\"Skip elements while predicate is true, then keep the rest.\")\nP[\"min_by\"] = R.fn(\"min_by\",assert(R[\"min_by\"]),\"Return Some(element) with the smallest key, or None when empty.\")\nP[\"max_by\"] = R.fn(\"max_by\",assert(R[\"max_by\"]),\"Return Some(element) with the largest key, or None when empty.\")\nP[\"sort_by\"] = R.fn(\"sort_by\",assert(R[\"sort_by\"]),\"Return a copy sorted by the key returned from keyfn.\")\nP[\"index_of\"] = R.fn(\"index_of\",assert(R[\"index_of\"]),\"Return the zero-based index of value, or -1 when absent.\")\nP[\"sum_by\"] = R.fn(\"sum_by\",assert(R[\"sum_by\"]),\"Sum values produced by fn for every element.\")\nP[\"entries\"] = R.fn(\"entries\",assert(R[\"entries\"]),\"Return key-value pairs in insertion order.\")\nP[\"has_key\"] = R.fn(\"has_key\",assert(R[\"has_key\"]),\"Return true when key exists in the map.\")\nP[\"get_or\"] = R.fn(\"get_or\",assert(R[\"get_or\"]),\"Return the value for key, or fallback when the key is absent.\")\nP[\"merge\"] = R.fn(\"merge\",assert(R[\"merge\"]),\"Return a new map containing entries of left and right; right wins on duplicates.\")\nP[\"map_values\"] = R.fn(\"map_values\",assert(R[\"map_values\"]),\"Return a new map with transform applied to each entry value.\")\nP[\"put\"] = R.fn(\"put\",assert(R[\"put\"]),\"Set a key in place and return the map.\")\nP[\"update\"] = R.fn(\"update\",assert(R[\"update\"]),\"Replace an existing value with transform(value) and return the map.\")\nP[\"abs\"] = R.fn(\"abs\",assert(R[\"abs\"]),\"Return the absolute value.\")\nP[\"min\"] = R.fn(\"min\",assert(R[\"min\"]),\"Return the smaller of two numbers.\")\nP[\"max\"] = R.fn(\"max\",assert(R[\"max\"]),\"Return the larger of two numbers.\")\nP[\"clamp\"] = R.fn(\"clamp\",assert(R[\"clamp\"]),\"Clamp x into the inclusive range [low, high].\")\nP[\"floor\"] = R.fn(\"floor\",assert(R[\"floor\"]),\"Round down to an integer.\")\nP[\"ceil\"] = R.fn(\"ceil\",assert(R[\"ceil\"]),\"Round up to an integer.\")\nP[\"round\"] = R.fn(\"round\",assert(R[\"round\"]),\"Round to the nearest integer, halves away from zero.\")\nP[\"gcd\"] = R.fn(\"gcd\",assert(R[\"gcd\"]),\"Return the greatest common divisor of two integers.\")\nP[\"divmod\"] = R.fn(\"divmod\",assert(R[\"divmod\"]),\"Return the integer quotient and remainder as a tuple.\")\nP[\"parse_int\"] = R.fn(\"parse_int\",assert(R[\"parse_int\"]),\"Parse a decimal integer, returning None when invalid.\")\nP[\"parse_decimal\"] = R.fn(\"parse_decimal\",assert(R[\"parse_decimal\"]),\"Parse a decimal number, returning None when invalid.\")\nP[\"sqrt\"] = R.fn(\"sqrt\",assert(R[\"sqrt\"]),\"Return the square root with high-precision decimal iteration.\")\nP[\"pow\"] = R.fn(\"pow\",assert(R[\"pow\"]),\"Raise x to an integer power.\")\nP[\"random\"] = R.fn(\"random\",assert(R[\"random\"]),\"Return a random decimal in [0, 1).\")\nP[\"random_int\"] = R.fn(\"random_int\",assert(R[\"random_int\"]),\"Return a random integer in [low, high].\")\nP[\"random_seed\"] = R.fn(\"random_seed\",assert(R[\"random_seed\"]),\"Seed the pseudo-random generator.\")\nP[\"cli_args\"] = R.fn(\"cli_args\",assert(R[\"cli_args\"]),\"Return command line arguments as a list of strings.\")\nP[\"env\"] = R.fn(\"env\",assert(R[\"env\"]),\"Read an environment variable as Option'Str.\")\nP[\"read_file\"] = R.fn(\"read_file\",assert(R[\"read_file\"]),\"Read a whole file as Result'Str'Str.\")\nP[\"write_file\"] = R.fn(\"write_file\",assert(R[\"write_file\"]),\"Write text to a file, returning Ok(true) or Err(message).\")\nP[\"read_stdin\"] = R.fn(\"read_stdin\",assert(R[\"read_stdin\"]),\"Read all of standard input as Result'Str'Str.\")\nP[\"exit\"] = R.fn(\"exit\",assert(R[\"exit\"]),\"Exit the process with an integer status code.\")\nP[\"path_join\"] = R.fn(\"path_join\",assert(R[\"path_join\"]),\"Join two path segments.\")\nP[\"path_dirname\"] = R.fn(\"path_dirname\",assert(R[\"path_dirname\"]),\"Return the directory portion of a path.\")\nP[\"path_basename\"] = R.fn(\"path_basename\",assert(R[\"path_basename\"]),\"Return the final component of a path.\")\nP[\"path_ext\"] = R.fn(\"path_ext\",assert(R[\"path_ext\"]),\"Return the final extension including the dot, or an empty string.\")\n\n\n") end

end
return R.None
end end
error("no matching clause for runtime_bundle") end)
v1558["runtime_bundle"] = v1559
end
local v1560 = {__module=true}
do
local v1561
local v1562
local v1563
local v1564
local v1565
local v1566
local v1567
local v1568
local v1569
local v1570
local v1571
local v1572
local v1573
local v1574
local v1575
local v1576
local v1577
local v1578
local v1579
local v1580
local v1581
local v1582
local v1583
local v1584
local v1585
local v1586
local v1587
local v1588
local v1589
local v1590
local v1591
local v1592
local v1593
local v1594
local v1595
local v1596
local v1597
local v1598
local v1599
local v1600
local v1601
local v1602
local v1603
local v1604
local v1605
local v1606
local v1607
local v1608
local v1609
local v1610
local v1611
local v1612
local v1613
local v1614
local v1615
local v1616
local v1617
local v1618
local v1619
local v1620
local v1621
local v1622
local v1623
local v1624
local v1625
local v1626
local v1627
local v1628
local v1629
local v1630
v1561 = R.fn("proj_starts_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v1631 = R.patternArg(A,K,0,"s")
local v1632 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v1631),R.call(P["len"],v1632)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1631,R.num("1"),R.call(P["len"],v1632)),v1632)) end

end
return R.None
end end
error("no matching clause for proj_starts_with") end)
v1560["proj_starts_with"] = v1561
v1562 = R.fn("proj_name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v1633 = R.patternArg(A,K,0,"items")
local v1634 = R.patternArg(A,K,1,"want")

do
for v1635 in R.iter(v1633) do
if true then
local v1636 = v1635

if R.bin("==",v1636,v1634) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for proj_name_in_list") end)
v1560["proj_name_in_list"] = v1562
v1563 = R.fn("proj_trim",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1637 = R.patternArg(A,K,0,"s")

do
local v1638 = R.num("1")
local v1639 = R.call(P["len"],v1637)
while (R.bin("<=",v1638,v1639) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1637,v1638),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1637,v1638),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1637,v1638),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1637,v1638),R.num("10")))) do
v1638 = R.assign(v1638,R.bin("+",v1638,R.num("1")))
end
while (R.bin(">=",v1639,v1638) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1637,v1639),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1637,v1639),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1637,v1639),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1637,v1639),R.num("10")))) do
v1639 = R.assign(v1639,R.bin("-",v1639,R.num("1")))
end
if R.bin("<",v1639,v1638) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1637,v1638,v1639) end

end
return R.None
end end
error("no matching clause for proj_trim") end)
v1560["proj_trim"] = v1563
v1564 = R.fn("proj_split_lines",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1640 = R.patternArg(A,K,0,"src")

do
local v1641 = R.list()
local v1642 = R.num("1")
local v1643 = R.num("1")
local v1644 = R.call(P["len"],v1640)
while R.bin("<=",v1643,v1644) do
local v1645 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1640,v1643)
if (R.bin("==",v1645,R.num("10")) or R.bin("==",v1645,R.num("13"))) then
R.call(P["push_back"],v1641,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1640,v1642,R.bin("-",v1643,R.num("1"))))
if ((R.bin("==",v1645,R.num("13")) and R.bin("<=",R.bin("+",v1643,R.num("1")),v1644)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1640,R.bin("+",v1643,R.num("1"))),R.num("10"))) then
v1643 = R.assign(v1643,R.bin("+",v1643,R.num("1")))
end
v1642 = R.assign(v1642,R.bin("+",v1643,R.num("1")))
end
v1643 = R.assign(v1643,R.bin("+",v1643,R.num("1")))
end
if R.bin("<=",v1642,v1644) then
R.call(P["push_back"],v1641,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1640,v1642,v1644))
end
do return v1641 end

end
return R.None
end end
error("no matching clause for proj_split_lines") end)
v1560["proj_split_lines"] = v1564
v1565 = R.fn("proj_find_byte",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","target","from"},false,false) then
local v1646 = R.patternArg(A,K,0,"s")
local v1647 = R.patternArg(A,K,1,"target")
local v1648 = R.patternArg(A,K,2,"from")

do
local v1649 = v1648
local v1650 = R.call(P["len"],v1646)
while R.bin("<=",v1649,v1650) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1646,v1649),v1647) then
do return v1649 end
end
v1649 = R.assign(v1649,R.bin("+",v1649,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_byte") end)
v1560["proj_find_byte"] = v1565
v1566 = R.fn("proj_find_sub",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","needle"},false,false) then
local v1651 = R.patternArg(A,K,0,"s")
local v1652 = R.patternArg(A,K,1,"needle")

do
local v1653 = R.call(P["len"],v1651)
local v1654 = R.call(P["len"],v1652)
if R.bin("==",v1654,R.num("0")) then
do return R.num("1") end
end
local v1655 = R.num("1")
while R.bin("<=",R.bin("-",R.bin("+",v1655,v1654),R.num("1")),v1653) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1651,v1655,R.bin("-",R.bin("+",v1655,v1654),R.num("1"))),v1652) then
do return v1655 end
end
v1655 = R.assign(v1655,R.bin("+",v1655,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_sub") end)
v1560["proj_find_sub"] = v1566
v1567 = R.fn("proj_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1656 = R.patternArg(A,K,0,"s")

do
local v1657 = R.call(v1565,v1656,R.num("34"),R.num("1"))
if R.bin("<",v1657,R.num("0")) then
do return "" end
end
local v1658 = R.call(v1565,v1656,R.num("34"),R.bin("+",v1657,R.num("1")))
if R.bin("<",v1658,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1656,R.bin("+",v1657,R.num("1")),R.bin("-",v1658,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_quoted") end)
v1560["proj_quoted"] = v1567
v1568 = R.fn("proj_all_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1659 = R.patternArg(A,K,0,"s")

do
local v1660 = R.list()
local v1661 = R.num("1")
local v1662 = R.call(P["len"],v1659)
while R.bin("<=",v1661,v1662) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1659,v1661),R.num("34")) then
local v1663 = R.call(v1565,v1659,R.num("34"),R.bin("+",v1661,R.num("1")))
if R.bin("<",v1663,R.num("0")) then
do return v1660 end
end
R.call(P["push_back"],v1660,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1659,R.bin("+",v1661,R.num("1")),R.bin("-",v1663,R.num("1"))))
v1661 = R.assign(v1661,R.bin("+",v1663,R.num("1")))
else
v1661 = R.assign(v1661,R.bin("+",v1661,R.num("1")))
end
end
do return v1660 end

end
return R.None
end end
error("no matching clause for proj_all_quoted") end)
v1560["proj_all_quoted"] = v1568
v1569 = R.fn("proj_attr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"rest","key"},false,false) then
local v1664 = R.patternArg(A,K,0,"rest")
local v1665 = R.patternArg(A,K,1,"key")

do
local v1666 = R.call(v1566,v1664,v1665)
if R.bin("<",v1666,R.num("0")) then
do return "" end
end
local v1667 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1664,R.bin("+",v1666,R.call(P["len"],v1665)),R.call(P["len"],v1664))
local v1668 = R.call(v1565,v1667,R.num("61"),R.num("1"))
if R.bin("<",v1668,R.num("0")) then
do return "" end
end
do return R.call(v1567,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1667,R.bin("+",v1668,R.num("1")),R.call(P["len"],v1667))) end

end
return R.None
end end
error("no matching clause for proj_attr") end)
v1560["proj_attr"] = v1569
v1570 = R.fn("proj_lower",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1669 = R.patternArg(A,K,0,"s")

do
local v1670 = R.list()
local v1671 = R.num("1")
local v1672 = R.call(P["len"],v1669)
while R.bin("<=",v1671,v1672) do
local v1673 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1669,v1671)
if (R.bin(">=",v1673,R.num("65")) and R.bin("<=",v1673,R.num("90"))) then
v1673 = R.assign(v1673,R.bin("+",v1673,R.num("32")))
end
R.call(P["push_back"],v1670,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v1673))
v1671 = R.assign(v1671,R.bin("+",v1671,R.num("1")))
end
do return R.call(P["join"],v1670,"") end

end
return R.None
end end
error("no matching clause for proj_lower") end)
v1560["proj_lower"] = v1570
v1571 = R.fn("proj_repo_normalize",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1674 = R.patternArg(A,K,0,"s")

do
local v1675 = R.call(v1563,v1674)
while (R.bin(">",R.call(P["len"],v1675),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1675,R.call(P["len"],v1675)),R.num("47"))) do
v1675 = R.assign(v1675,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1675,R.num("1"),R.bin("-",R.call(P["len"],v1675),R.num("1"))))
end
if (R.bin(">=",R.call(P["len"],v1675),R.num("4")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1675,R.bin("-",R.call(P["len"],v1675),R.num("3")),R.call(P["len"],v1675)),".git")) then
v1675 = R.assign(v1675,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1675,R.num("1"),R.bin("-",R.call(P["len"],v1675),R.num("4"))))
end
while (R.bin(">",R.call(P["len"],v1675),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1675,R.call(P["len"],v1675)),R.num("47"))) do
v1675 = R.assign(v1675,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1675,R.num("1"),R.bin("-",R.call(P["len"],v1675),R.num("1"))))
end
if R.call(v1561,v1675,"https://") then
v1675 = R.assign(v1675,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1675,R.num("9"),R.call(P["len"],v1675)))
end
if R.call(v1561,v1675,"github.com/") then
do return R.call(v1570,v1675) end
end
do return v1675 end

end
return R.None
end end
error("no matching clause for proj_repo_normalize") end)
v1560["proj_repo_normalize"] = v1571
v1572 = R.fn("parse_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1676 = R.patternArg(A,K,0,"src")

do
local v1677 = ""
local v1678 = R.list()
local v1679 = R.list()
local v1680 = R.list()
local v1681 = ""
local v1682 = R.list()
local v1683 = R.list()
local v1684 = ""
for v1685 in R.iter(R.call(v1564,v1676)) do
if true then
local v1686 = v1685

local v1687 = R.call(v1563,v1686)
if R.bin("==",R.call(P["len"],v1687),R.num("0")) then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.num("1"),R.num("1")),"#") then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.num("1"),R.num("1")),"[") then
local v1688 = R.call(v1565,v1687,R.num("93"),R.num("2"))
if R.bin(">",v1688,R.num("0")) then
v1684 = R.assign(v1684,R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.num("2"),R.bin("-",v1688,R.num("1")))))
end
elseif (R.bin("==",v1684,"") and R.call(v1561,v1687,"module")) then
local v1689 = R.call(v1565,v1687,R.num("61"),R.num("1"))
if R.bin(">",v1689,R.num("0")) then
v1677 = R.assign(v1677,R.call(v1571,R.call(v1567,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.bin("+",v1689,R.num("1")),R.call(P["len"],v1687)))))
end
elseif (R.bin("==",v1684,"") and R.call(v1561,v1687,"targets")) then
local v1690 = R.call(v1565,v1687,R.num("61"),R.num("1"))
if R.bin(">",v1690,R.num("0")) then
for v1691 in R.iter(R.call(v1568,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.bin("+",v1690,R.num("1")),R.call(P["len"],v1687)))) do
if true then
local v1692 = v1691

R.call(P["push_back"],v1682,v1692)
end end
end
elseif (R.bin("==",v1684,"") and R.call(v1561,v1687,"target")) then
local v1693 = R.call(v1565,v1687,R.num("61"),R.num("1"))
if R.bin(">",v1693,R.num("0")) then
v1681 = R.assign(v1681,R.call(v1567,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.bin("+",v1693,R.num("1")),R.call(P["len"],v1687))))
end
elseif R.bin("==",v1684,"dependencies") then
local v1694 = R.call(v1565,v1687,R.num("61"),R.num("1"))
if R.bin(">",v1694,R.num("0")) then
local v1695 = R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.num("1"),R.bin("-",v1694,R.num("1"))))
local v1696 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.bin("+",v1694,R.num("1")),R.call(P["len"],v1687))
R.call(P["push_back"],v1678,R.list(v1695,R.call(v1571,R.call(v1569,v1696,"git")),R.call(v1569,v1696,"version"),R.call(v1569,v1696,"kind"),R.call(v1569,v1696,"entry"),R.call(v1569,v1696,"cdef")))
end
elseif R.bin("==",v1684,"replace") then
local v1697 = R.call(v1565,v1687,R.num("61"),R.num("1"))
if R.bin(">",v1697,R.num("0")) then
local v1698 = R.call(v1571,R.call(v1567,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.num("1"),R.bin("-",v1697,R.num("1")))))
local v1699 = R.call(v1567,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.bin("+",v1697,R.num("1")),R.call(P["len"],v1687)))
R.call(P["push_back"],v1679,R.list(v1698,v1699))
end
elseif R.bin("==",v1684,"workspace") then
if R.call(v1561,v1687,"members") then
local v1700 = R.call(v1565,v1687,R.num("61"),R.num("1"))
if R.bin(">",v1700,R.num("0")) then
for v1701 in R.iter(R.call(v1568,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.bin("+",v1700,R.num("1")),R.call(P["len"],v1687)))) do
if true then
local v1702 = v1701

R.call(P["push_back"],v1680,v1702)
end end
end
end
elseif R.bin("==",v1684,"external") then
local v1703 = R.call(v1565,v1687,R.num("61"),R.num("1"))
if R.bin(">",v1703,R.num("0")) then
local v1704 = R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.num("1"),R.bin("-",v1703,R.num("1"))))
local v1705 = R.call(v1567,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1687,R.bin("+",v1703,R.num("1")),R.call(P["len"],v1687)))
R.call(P["push_back"],v1683,R.list(v1704,v1705))
end
end
end end
do return R.list(v1677,v1678,v1679,v1680,v1681,v1682,v1683) end

end
return R.None
end end
error("no matching clause for parse_manifest") end)
v1560["parse_manifest"] = v1572
v1573 = R.fn("project_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1706 = R.patternArg(A,K,0,"root")

do
local v1707 = R.call(P["read_file"],R.bin("+",v1706,"/simp.toml"))
if R.call(P["is_err"],v1707) then
do return R.list() end
end
do return R.call(v1572,R.call(P["unwrap"],v1707)) end

end
return R.None
end end
error("no matching clause for project_manifest") end)
v1560["project_manifest"] = v1573
v1574 = R.fn("proj_toml_array",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v1708 = R.patternArg(A,K,0,"items")

do
if R.bin("==",R.call(P["len"],v1708),R.num("0")) then
do return "[]" end
end
local v1709 = R.list()
for v1710 in R.iter(v1708) do
if true then
local v1711 = v1710

R.call(P["push_back"],v1709,R.bin("+",R.bin("+","'",v1711),"'"))
end end
do return R.bin("+",R.bin("+","[",R.call(P["join"],v1709,", ")),"]") end

end
return R.None
end end
error("no matching clause for proj_toml_array") end)
v1560["proj_toml_array"] = v1574
v1575 = R.fn("proj_find_pair",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","key"},false,false) then
local v1712 = R.patternArg(A,K,0,"items")
local v1713 = R.patternArg(A,K,1,"key")

do
for v1714 in R.iter(v1712) do
if true then
local v1715 = v1714

if R.bin("==",R.get(v1715,R.num("0")),v1713) then
do return v1715 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for proj_find_pair") end)
v1560["proj_find_pair"] = v1575
v1576 = R.fn("project_normalized_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1716 = R.patternArg(A,K,0,"root")

do
local v1717 = R.call(P["read_file"],R.bin("+",v1716,"/simp.toml"))
if R.call(P["is_err"],v1717) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v1716))
end
local v1718 = R.call(v1572,R.call(P["unwrap"],v1717))
local v1719 = R.get(v1718,R.num("0"))
local v1720 = R.get(v1718,R.num("1"))
local v1721 = R.get(v1718,R.num("2"))
local v1722 = R.get(v1718,R.num("3"))
local v1723 = R.get(v1718,R.num("4"))
if R.bin("==",v1723,"") then
v1723 = R.assign(v1723,"luajit")
end
local v1724 = R.get(v1718,R.num("5"))
local v1725 = R.get(v1718,R.num("6"))
local v1726 = R.list(R.bin("+",R.bin("+","module = '",v1719),"'"),R.bin("+",R.bin("+","target = '",v1723),"'"),R.bin("+","targets = ",R.call(v1574,v1724)),"")
if R.bin(">",R.call(P["len"],v1720),R.num("0")) then
R.call(P["push_back"],v1726,"[dependencies]")
local v1727 = R.list()
for v1728 in R.iter(v1720) do
if true then
local v1729 = v1728

R.call(P["push_back"],v1727,R.get(v1729,R.num("0")))
end end
v1727 = R.assign(v1727,R.call(v1598,v1727))
for v1730 in R.iter(v1727) do
if true then
local v1731 = v1730

local v1732 = R.call(v1575,v1720,v1731)
R.call(P["push_back"],v1726,R.bin("+",R.bin("+","[dependencies.",v1731),"]"))
R.call(P["push_back"],v1726,R.bin("+",R.bin("+","git = '",R.get(v1732,R.num("1"))),"'"))
R.call(P["push_back"],v1726,R.bin("+",R.bin("+","version = '",R.get(v1732,R.num("2"))),"'"))
if R.bin("!=",R.get(v1732,R.num("3")),"") then
R.call(P["push_back"],v1726,R.bin("+",R.bin("+","kind = '",R.get(v1732,R.num("3"))),"'"))
end
if R.bin("!=",R.get(v1732,R.num("4")),"") then
R.call(P["push_back"],v1726,R.bin("+",R.bin("+","entry = '",R.get(v1732,R.num("4"))),"'"))
end
if (R.bin(">",R.call(P["len"],v1732),R.num("5")) and R.bin("!=",R.get(v1732,R.num("5")),"")) then
R.call(P["push_back"],v1726,R.bin("+",R.bin("+","cdef = '",R.get(v1732,R.num("5"))),"'"))
end
R.call(P["push_back"],v1726,"")
end end
end
R.call(P["push_back"],v1726,"[replace]")
local v1733 = R.list()
for v1734 in R.iter(v1721) do
if true then
local v1735 = v1734

R.call(P["push_back"],v1733,R.get(v1735,R.num("0")))
end end
v1733 = R.assign(v1733,R.call(v1598,v1733))
for v1736 in R.iter(v1733) do
if true then
local v1737 = v1736

local v1738 = R.call(v1575,v1721,v1737)
R.call(P["push_back"],v1726,R.bin("+",R.bin("+",R.bin("+",R.bin("+","'",v1737),"' = '"),R.get(v1738,R.num("1"))),"'"))
end end
if R.bin(">",R.call(P["len"],v1733),R.num("0")) then
R.call(P["push_back"],v1726,"")
end
R.call(P["push_back"],v1726,"[workspace]")
R.call(P["push_back"],v1726,R.bin("+","members = ",R.call(v1574,v1722)))
if R.bin(">",R.call(P["len"],v1725),R.num("0")) then
R.call(P["push_back"],v1726,"")
R.call(P["push_back"],v1726,"[external]")
local v1739 = R.list()
for v1740 in R.iter(v1725) do
if true then
local v1741 = v1740

R.call(P["push_back"],v1739,R.get(v1741,R.num("0")))
end end
v1739 = R.assign(v1739,R.call(v1598,v1739))
for v1742 in R.iter(v1739) do
if true then
local v1743 = v1742

local v1744 = R.call(v1575,v1725,v1743)
R.call(P["push_back"],v1726,R.bin("+",R.bin("+",R.bin("+",v1743," = '"),R.get(v1744,R.num("1"))),"'"))
end end
end
do return R.bin("+",R.call(P["join"],v1726,"\n"),"\n") end

end
return R.None
end end
error("no matching clause for project_normalized_manifest") end)
v1560["project_normalized_manifest"] = v1576
v1577 = R.fn("project_is_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"path"},false,false) then
local v1745 = R.patternArg(A,K,0,"path")

do
do return (not R.call(P["is_err"],R.call(P["read_file"],R.bin("+",v1745,"/simp.toml")))) end

end
return R.None
end end
error("no matching clause for project_is_dir") end)
v1560["project_is_dir"] = v1577
v1578 = R.fn("project_entry_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1746 = R.patternArg(A,K,0,"root")

do
local v1747 = R.call(P["read_file"],R.bin("+",v1746,"/src/main.simp"))
local v1748 = R.call(P["read_file"],R.bin("+",v1746,"/src/lib.simp"))
if (not R.call(P["is_err"],v1747)) then
if (not R.call(P["is_err"],v1748)) then
do return R.bin("+",R.bin("+",R.call(P["unwrap"],v1748),"\n"),R.call(P["unwrap"],v1747)) end
end
do return R.call(P["unwrap"],v1747) end
end
if (not R.call(P["is_err"],v1748)) then
do return R.call(P["unwrap"],v1748) end
end
R.call(v295["fail"],"project has neither src/main.simp nor src/lib.simp")
do return "" end

end
return R.None
end end
error("no matching clause for project_entry_source") end)
v1560["project_entry_source"] = v1578
v1579 = R.fn("project_lookup_local",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"local_dirs","repo"},false,false) then
local v1749 = R.patternArg(A,K,0,"local_dirs")
local v1750 = R.patternArg(A,K,1,"repo")

do
local v1751 = R.bin("-",R.call(P["len"],v1749),R.num("1"))
while R.bin(">=",v1751,R.num("0")) do
if R.bin("==",R.get(R.get(v1749,v1751),R.num("0")),v1750) then
do return R.get(R.get(v1749,v1751),R.num("1")) end
end
v1751 = R.assign(v1751,R.bin("-",v1751,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for project_lookup_local") end)
v1560["project_lookup_local"] = v1579
v1580 = R.fn("project_parse_units",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dir","ctx"},false,false) then
local v1752 = R.patternArg(A,K,0,"src")
local v1753 = R.patternArg(A,K,1,"dir")
local v1754 = R.patternArg(A,K,2,"ctx")

do
R.call(v643["set_lex_file"],R.bin("+",v1753,"/lib.simp"))
R.call(v295["set_source_file"],R.bin("+",v1753,"/lib.simp"))
local v1755 = R.call(v643["lex"],v1752)
local v1756 = R.list(v1755,R.num("0"),false,R.list())
local v1757 = R.call(v295["parse_program"],v1756)
R.call(v725["resolve_uses"],v1757,v1753,v1754)
do return v1757 end

end
return R.None
end end
error("no matching clause for project_parse_units") end)
v1560["project_parse_units"] = v1580
v1581 = R.fn("project_local_dirs",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v1758 = R.patternArg(A,K,0,"root")
local v1759 = R.patternArg(A,K,1,"manifest")

do
local v1760 = R.list()
for v1761 in R.iter(R.get(v1759,R.num("3"))) do
if true then
local v1762 = v1761

local v1763 = R.bin("+",R.bin("+",v1758,"/"),v1762)
local v1764 = R.call(v1573,v1763)
if (R.bin(">",R.call(P["len"],v1764),R.num("0")) and R.bin("!=",R.get(v1764,R.num("0")),"")) then
R.call(P["push_back"],v1760,R.list(R.get(v1764,R.num("0")),v1763))
end
end end
for v1765 in R.iter(R.get(v1759,R.num("2"))) do
if true then
local v1766 = v1765

R.call(P["push_back"],v1760,R.list(R.get(v1766,R.num("0")),R.bin("+",R.bin("+",v1758,"/"),R.get(v1766,R.num("1")))))
end end
do return v1760 end

end
return R.None
end end
error("no matching clause for project_local_dirs") end)
v1560["project_local_dirs"] = v1581
v1582 = R.fn("proj_alloc_var",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v1767 = R.patternArg(A,K,0,"ctx")
local v1768 = R.patternArg(A,K,1,"prefix")

do
local v1769 = R.get(v1767,R.num("11"))
local v1770 = R.get(v1769,R.num("0"))
R.set(v1769,R.num("0"),R.bin("+",v1770,R.num("1")))
do return R.bin("+",R.bin("+","_",v1768),R.call(R["str"],v1770)) end

end
return R.None
end end
error("no matching clause for proj_alloc_var") end)
v1560["proj_alloc_var"] = v1582
v1583 = R.fn("proj_add_prelude_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","line"},false,false) then
local v1771 = R.patternArg(A,K,0,"ctx")
local v1772 = R.patternArg(A,K,1,"line")

do
R.call(P["push_back"],R.get(v1771,R.num("15")),v1772)
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_add_prelude_line") end)
v1560["proj_add_prelude_line"] = v1583
v1584 = R.fn("proj_add_external_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","alias","var"},false,false) then
local v1773 = R.patternArg(A,K,0,"ctx")
local v1774 = R.patternArg(A,K,1,"alias")
local v1775 = R.patternArg(A,K,2,"var")

do
R.call(P["push_back"],R.get(v1773,R.num("10")),R.list(v1774,v1775))
R.call(P["push_back"],R.get(v1773,R.num("14")),v1774)
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_add_external_binding") end)
v1560["proj_add_external_binding"] = v1584
v1585 = R.fn("proj_lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1776 = R.patternArg(A,K,0,"s")

do
local v1777 = R.list()
R.call(P["push_back"],v1777,"\"")
local v1778 = R.num("1")
local v1779 = R.call(P["len"],v1776)
while R.bin("<=",v1778,v1779) do
local v1780 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1776,v1778)
if R.bin("==",v1780,R.num("34")) then
R.call(P["push_back"],v1777,"\\\"")
elseif R.bin("==",v1780,R.num("92")) then
R.call(P["push_back"],v1777,"\\\\")
elseif R.bin("==",v1780,R.num("10")) then
R.call(P["push_back"],v1777,"\\n")
elseif R.bin("==",v1780,R.num("13")) then
R.call(P["push_back"],v1777,"\\r")
elseif R.bin("==",v1780,R.num("9")) then
R.call(P["push_back"],v1777,"\\t")
else
R.call(P["push_back"],v1777,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1776,v1778,v1778))
end
v1778 = R.assign(v1778,R.bin("+",v1778,R.num("1")))
end
R.call(P["push_back"],v1777,"\"")
do return R.call(P["join"],v1777,"") end

end
return R.None
end end
error("no matching clause for proj_lua_quote") end)
v1560["proj_lua_quote"] = v1585
v1586 = R.fn("proj_install_lua_dep",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","dir","entry","ctx"},false,false) then
local v1781 = R.patternArg(A,K,0,"alias")
local v1782 = R.patternArg(A,K,1,"dir")
local v1783 = R.patternArg(A,K,2,"entry")
local v1784 = R.patternArg(A,K,3,"ctx")

do
if ((((R.bin("==",v1783,"") or R.bin("<",R.call(P["len"],v1783),R.num("4"))) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1783,R.bin("-",R.call(P["len"],v1783),R.num("3")),R.call(P["len"],v1783)),".lua")) or R.bin(">=",R.call(v1566,v1783,".."),R.num("0"))) or R.call(v1561,v1783,"/")) then
R.call(v295["fail"],R.bin("+","invalid Lua entry ",v1783))
end
local v1785 = R.bin("+",R.bin("+",v1782,"/"),v1783)
local v1786 = R.call(P["read_file"],v1785)
if R.call(P["is_err"],v1786) then
R.call(v295["fail"],R.bin("+","missing Lua dependency entry ",v1785))
end
local v1787 = R.call(P["unwrap"],v1786)
if R.call(v1561,v1787,"#!") then
v1787 = R.assign(v1787,R.bin("+","--",v1787))
end
local v1788 = R.call(v1582,v1784,"dep")
R.call(v1584,v1784,v1781,v1788)
R.call(v1583,v1784,R.bin("+",R.bin("+","local ",v1788)," = {__module=true}"))
R.call(v1583,v1784,"do")
R.call(v1583,v1784,"    local loader = loadstring or load")
R.call(v1583,v1784,R.bin("+",R.bin("+",R.bin("+",R.bin("+","    local chunk = assert(loader(",R.call(v1585,v1787)),", "),R.call(v1585,R.bin("+",R.bin("+",R.bin("+","@",v1781),"/"),v1783))),"))"))
R.call(v1583,v1784,"    local value = chunk()")
R.call(v1583,v1784,"    assert(type(value) == 'table' or type(value) == 'function', 'Lua entry must return a table or function')")
R.call(v1583,v1784,"    if type(value) == 'function' then value = {default = value} end")
R.call(v1583,v1784,R.bin("+",R.bin("+","    for k, v in pairs(value) do ",v1788),"[tostring(k)] = v end"))
R.call(v1583,v1784,"end")
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_install_lua_dep") end)
v1560["proj_install_lua_dep"] = v1586
v1587 = R.fn("proj_c_has",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","sub"},false,false) then
local v1789 = R.patternArg(A,K,0,"s")
local v1790 = R.patternArg(A,K,1,"sub")

do
do return R.bin(">=",R.call(v1566,v1789,v1790),R.num("0")) end

end
return R.None
end end
error("no matching clause for proj_c_has") end)
v1560["proj_c_has"] = v1587
v1588 = R.fn("proj_c_first_word",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1791 = R.patternArg(A,K,0,"s")

do
local v1792 = R.num("1")
local v1793 = R.list()
while R.bin("<=",v1792,R.call(P["len"],v1791)) do
local v1794 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1791,v1792)
if (((R.bin(">=",v1794,R.num("65")) and R.bin("<=",v1794,R.num("90"))) or (R.bin(">=",v1794,R.num("97")) and R.bin("<=",v1794,R.num("122")))) or R.bin("==",v1794,R.num("95"))) then
R.call(P["push_back"],v1793,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1791,v1792,v1792))
v1792 = R.assign(v1792,R.bin("+",v1792,R.num("1")))
else
break
end
end
do return R.call(P["join"],v1793,"") end

end
return R.None
end end
error("no matching clause for proj_c_first_word") end)
v1560["proj_c_first_word"] = v1588
v1589 = R.fn("proj_c_skip_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1795 = R.patternArg(A,K,0,"s")

do
local v1796 = R.call(v1588,v1795)
do return (((((((((((((((R.bin("==",v1796,"if") or R.bin("==",v1796,"for")) or R.bin("==",v1796,"while")) or R.bin("==",v1796,"switch")) or R.bin("==",v1796,"return")) or R.bin("==",v1796,"else")) or R.bin("==",v1796,"sizeof")) or R.bin("==",v1796,"typedef")) or R.bin("==",v1796,"struct")) or R.bin("==",v1796,"enum")) or R.bin("==",v1796,"union")) or R.bin("==",v1796,"static")) or R.call(v1561,v1795,"#")) or R.call(v1561,v1795,"//")) or R.call(v1561,v1795,"/*")) or R.call(v1561,v1795,"*")) end

end
return R.None
end end
error("no matching clause for proj_c_skip_line") end)
v1560["proj_c_skip_line"] = v1589
v1590 = R.fn("proj_c_type",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"words"},false,false) then
local v1797 = R.patternArg(A,K,0,"words")

do
local v1798 = R.bin("+",R.bin("+"," ",v1797)," ")
if (R.call(v1587,v1798," char ") and R.call(v1587,v1798,"*")) then
do return R.list("const char *","string") end
end
if R.call(v1587,v1798," void ") then
do return R.list("void","void") end
end
if R.call(v1587,v1798," double ") then
do return R.list("double","number") end
end
if R.call(v1587,v1798," float ") then
do return R.list("float","number") end
end
if R.call(v1587,v1798," long long ") then
do return R.list("long long","integer") end
end
if R.call(v1587,v1798," unsigned long ") then
do return R.list("unsigned long","integer") end
end
if R.call(v1587,v1798," unsigned int ") then
do return R.list("unsigned int","integer") end
end
if R.call(v1587,v1798," unsigned ") then
do return R.list("unsigned int","integer") end
end
if R.call(v1587,v1798," long ") then
do return R.list("long","integer") end
end
if R.call(v1587,v1798," short ") then
do return R.list("short","integer") end
end
if R.call(v1587,v1798," size_t ") then
do return R.list("size_t","integer") end
end
if R.call(v1587,v1798," int ") then
do return R.list("int","integer") end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for proj_c_type") end)
v1560["proj_c_type"] = v1590
v1591 = R.fn("proj_c_parse_param",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"param"},false,false) then
local v1799 = R.patternArg(A,K,0,"param")

do
local v1800 = R.call(v1563,v1799)
if (R.bin("==",v1800,"") or R.bin("==",v1800,"void")) then
do return R.list() end
end
local v1801 = R.call(v1590,v1800)
if R.bin("==",R.call(P["len"],v1801),R.num("0")) then
R.call(v295["fail"],R.bin("+","unsupported C parameter type ",v1800))
end
do return v1801 end

end
return R.None
end end
error("no matching clause for proj_c_parse_param") end)
v1560["proj_c_parse_param"] = v1591
v1592 = R.fn("proj_c_parse_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line"},false,false) then
local v1802 = R.patternArg(A,K,0,"line")

do
local v1803 = R.call(v1563,v1802)
if (R.bin("==",R.call(P["len"],v1803),R.num("0")) or R.call(v1589,v1803)) then
do return R.list() end
end
local v1804 = R.call(v1565,v1803,R.num("40"),R.num("1"))
if R.bin("<=",v1804,R.num("1")) then
do return R.list() end
end
local v1805 = R.bin("-",v1804,R.num("1"))
while (R.bin(">=",v1805,R.num("1")) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1803,v1805),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1803,v1805),R.num("9")))) do
v1805 = R.assign(v1805,R.bin("-",v1805,R.num("1")))
end
local v1806 = v1805
while R.bin(">=",v1806,R.num("1")) do
local v1807 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1803,v1806)
if ((((R.bin(">=",v1807,R.num("65")) and R.bin("<=",v1807,R.num("90"))) or (R.bin(">=",v1807,R.num("97")) and R.bin("<=",v1807,R.num("122")))) or (R.bin(">=",v1807,R.num("48")) and R.bin("<=",v1807,R.num("57")))) or R.bin("==",v1807,R.num("95"))) then
v1806 = R.assign(v1806,R.bin("-",v1806,R.num("1")))
else
break
end
end
local v1808 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1803,R.bin("+",v1806,R.num("1")),v1805)
if R.bin("==",v1808,"") then
do return R.list() end
end
local v1809 = R.call(v1565,v1803,R.num("41"),R.bin("+",v1804,R.num("1")))
if R.bin("<",v1809,R.num("0")) then
do return R.list() end
end
local v1810 = R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1803,R.bin("+",v1809,R.num("1")),R.call(P["len"],v1803)))
if ((R.bin("!=",v1810,"") and (not R.call(v1561,v1810,"{"))) and (not R.call(v1561,v1810,";"))) then
do return R.list() end
end
local v1811 = R.call(v1590,R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1803,R.num("1"),v1806)))
if R.bin("==",R.call(P["len"],v1811),R.num("0")) then
do return R.list() end
end
local v1812 = R.list()
local v1813 = R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1803,R.bin("+",v1804,R.num("1")),R.bin("-",v1809,R.num("1"))))
if (R.bin("!=",v1813,"") and R.bin("!=",v1813,"void")) then
local v1814 = R.num("1")
local v1815 = R.num("1")
while R.bin("<=",v1815,R.call(P["len"],v1813)) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1813,v1815),R.num("44")) then
local v1816 = R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1813,v1814,R.bin("-",v1815,R.num("1"))))
if R.bin("!=",v1816,"") then
R.call(P["push_back"],v1812,R.call(v1591,v1816))
end
v1814 = R.assign(v1814,R.bin("+",v1815,R.num("1")))
end
v1815 = R.assign(v1815,R.bin("+",v1815,R.num("1")))
end
local v1817 = R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1813,v1814,R.call(P["len"],v1813)))
if R.bin("!=",v1817,"") then
R.call(P["push_back"],v1812,R.call(v1591,v1817))
end
end
do return R.list(v1808,R.get(v1811,R.num("0")),R.get(v1811,R.num("1")),v1812) end

end
return R.None
end end
error("no matching clause for proj_c_parse_line") end)
v1560["proj_c_parse_line"] = v1592
v1593 = R.fn("proj_c_functions",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1818 = R.patternArg(A,K,0,"src")

do
local v1819 = R.list()
local v1820 = R.list()
for v1821 in R.iter(R.call(v1564,v1818)) do
if true then
local v1822 = v1821

local v1823 = R.call(v1592,v1822)
if (R.bin(">",R.call(P["len"],v1823),R.num("0")) and (not R.call(v1562,v1820,R.get(v1823,R.num("0"))))) then
R.call(P["push_back"],v1820,R.get(v1823,R.num("0")))
R.call(P["push_back"],v1819,v1823)
end
end end
do return v1819 end

end
return R.None
end end
error("no matching clause for proj_c_functions") end)
v1560["proj_c_functions"] = v1593
v1594 = R.fn("proj_install_c_dep",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","dir","entry","cdef_extra","ctx"},false,false) then
local v1824 = R.patternArg(A,K,0,"alias")
local v1825 = R.patternArg(A,K,1,"dir")
local v1826 = R.patternArg(A,K,2,"entry")
local v1827 = R.patternArg(A,K,3,"cdef_extra")
local v1828 = R.patternArg(A,K,4,"ctx")

do
if ((((R.bin("==",v1826,"") or R.bin("<",R.call(P["len"],v1826),R.num("3"))) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1826,R.bin("-",R.call(P["len"],v1826),R.num("1")),R.call(P["len"],v1826)),".c")) or R.bin(">=",R.call(v1566,v1826,".."),R.num("0"))) or R.call(v1561,v1826,"/")) then
R.call(v295["fail"],R.bin("+","invalid C entry ",v1826))
end
local v1829 = R.bin("+",R.bin("+",v1825,"/"),v1826)
local v1830 = R.call(P["read_file"],v1829)
if R.call(P["is_err"],v1830) then
R.call(v295["fail"],R.bin("+","missing C dependency entry ",v1829))
end
local v1831 = R.call(P["unwrap"],v1830)
local v1832 = R.call(v1593,v1831)
if R.bin("==",R.call(P["len"],v1832),R.num("0")) then
R.call(v295["fail"],R.bin("+","no C functions found in ",v1829))
end
local v1833 = R.bin("+",R.bin("+",R.call(v1608),"/c/"),R.call(R["sha256"],v1831))
R.call(R["make_dir"],v1833)
local v1834 = R.bin("+",v1833,"/lib.so")
if (not R.call(R["path_exists"],v1834)) then
local v1835 = R.call(v1607,"CC")
if R.bin("==",v1835,"") then
v1835 = R.assign(v1835,"cc")
end
local v1836 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1835," -shared -fPIC -O2 -o "),R.call(R["shell_quote"],v1834))," "),R.call(R["shell_quote"],v1829))," -lm")
local v1837 = R.call(R["run_command"],v1836)
if R.bin("!=",R.get(v1837,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v1833)
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","compile C dependency ",v1824),": "),R.call(v1563,R.get(v1837,R.num("1")))))
end
end
local v1838 = R.list()
for v1839 in R.iter(v1832) do
if true then
local v1840 = v1839

local v1841 = R.list()
for v1842 in R.iter(R.get(v1840,R.num("3"))) do
if true then
local v1843 = v1842

R.call(P["push_back"],v1841,R.get(v1843,R.num("0")))
end end
if R.bin("==",R.call(P["len"],v1841),R.num("0")) then
R.call(P["push_back"],v1841,"void")
end
R.call(P["push_back"],v1838,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.get(v1840,R.num("1"))," "),R.get(v1840,R.num("0"))),"("),R.call(P["join"],v1841,", ")),");"))
end end
if R.bin("!=",v1827,"") then
v1838 = R.assign(v1838,R.list(v1827))
end
local v1844 = R.call(P["join"],v1838,"\n")
local v1845 = R.call(v1582,v1828,"dep")
R.call(v1584,v1828,v1824,v1845)
R.call(v1583,v1828,R.bin("+",R.bin("+","local ",v1845)," = {__module=true}"))
R.call(v1583,v1828,"do")
R.call(v1583,v1828,"    local ok, ffi = pcall(require, 'ffi')")
R.call(v1583,v1828,"    assert(ok, 'C dependency requires LuaJIT FFI')")
R.call(v1583,v1828,R.bin("+",R.bin("+","    ffi.cdef(",R.call(v1585,v1844)),")"))
R.call(v1583,v1828,R.bin("+",R.bin("+","    local lib = ffi.load(",R.call(v1585,v1834)),")"))
R.call(v1583,v1828,"    local function wrap(name)")
R.call(v1583,v1828,"        return function(...) return R.cvalue(lib[name](R.cargs(...))) end")
R.call(v1583,v1828,"    end")
for v1846 in R.iter(v1832) do
if true then
local v1847 = v1846

R.call(v1583,v1828,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","    ",v1845),"[\""),R.get(v1847,R.num("0"))),"\"] = wrap(\""),R.get(v1847,R.num("0"))),"\")"))
end end
R.call(v1583,v1828,"end")
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_install_c_dep") end)
v1560["proj_install_c_dep"] = v1594
v1595 = R.fn("project_load_packages",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","ctx"},false,false) then
local v1848 = R.patternArg(A,K,0,"root")
local v1849 = R.patternArg(A,K,1,"manifest")
local v1850 = R.patternArg(A,K,2,"ctx")

do
local v1851 = R.call(v1581,v1848,v1849)
local v1852 = R.call(P["read_file"],R.bin("+",v1848,"/simp.lock"))
local v1853 = ""
if (not R.call(P["is_err"],v1852)) then
v1853 = R.assign(v1853,R.call(P["unwrap"],v1852))
end
local v1854 = R.list()
for v1855 in R.iter(R.get(v1849,R.num("1"))) do
if true then
local v1856 = v1855

local v1857 = R.get(v1856,R.num("0"))
local v1858 = R.get(v1856,R.num("1"))
local v1859 = R.get(v1856,R.num("2"))
local v1860 = R.get(v1856,R.num("3"))
local v1861 = R.get(v1856,R.num("4"))
local v1862 = ""
if R.bin(">",R.call(P["len"],v1856),R.num("5")) then
v1862 = R.assign(v1862,R.get(v1856,R.num("5")))
end
local v1863 = R.call(v1579,v1851,v1858)
if R.bin("==",v1863,"") then
local v1864 = R.call(v1615,v1853,v1858,v1859)
local v1865 = R.call(v1614,v1858,v1859,v1864)
v1863 = R.assign(v1863,R.get(v1865,R.num("0")))
end
if R.bin("==",v1860,"lua") then
R.call(v1586,v1857,v1863,v1861,v1850)
elseif R.bin("==",v1860,"c") then
R.call(v1594,v1857,v1863,v1861,v1862,v1850)
else
local v1866 = R.call(P["read_file"],R.bin("+",v1863,"/src/lib.simp"))
if R.call(P["is_err"],v1866) then
R.call(v295["fail"],R.bin("+",R.bin("+","missing package source ",v1863),"/src/lib.simp"))
end
R.call(P["push_back"],R.get(v1850,R.num("14")),v1857)
R.call(P["push_back"],v1854,R.list(v1857,R.bin("+",v1863,"/src"),R.call(P["unwrap"],v1866)))
end
end end
for v1867 in R.iter(R.get(v1849,R.num("6"))) do
if true then
local v1868 = v1867

local v1869 = R.get(v1868,R.num("0"))
local v1870 = R.get(v1868,R.num("1"))
local v1871 = R.call(v1582,v1850,"dep")
R.call(v1584,v1850,v1869,v1871)
R.call(v1583,v1850,R.bin("+",R.bin("+","local ",v1871)," = {__module=true}"))
R.call(v1583,v1850,"do")
R.call(v1583,v1850,"    local x = _G")
local v1872 = R.list()
local v1873 = R.num("1")
local v1874 = R.num("1")
while R.bin("<=",v1874,R.call(P["len"],v1870)) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1870,v1874),R.num("46")) then
R.call(P["push_back"],v1872,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1870,v1873,R.bin("-",v1874,R.num("1"))))
v1873 = R.assign(v1873,R.bin("+",v1874,R.num("1")))
end
v1874 = R.assign(v1874,R.bin("+",v1874,R.num("1")))
end
R.call(P["push_back"],v1872,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1870,v1873,R.call(P["len"],v1870)))
for v1875 in R.iter(v1872) do
if true then
local v1876 = v1875

R.call(v1583,v1850,R.bin("+",R.bin("+","    x = x[",R.call(v1585,v1876)),"]"))
end end
R.call(v1583,v1850,R.bin("+",R.bin("+","    for k, v in pairs(x) do ",v1871),"[tostring(k)] = v end"))
R.call(v1583,v1850,"end")
end end
for v1877 in R.iter(v1854) do
if true then
local v1878 = v1877

local v1879 = R.call(v1580,R.get(v1878,R.num("2")),R.get(v1878,R.num("1")),v1850)
R.call(P["push_back"],R.get(v1850,R.num("3")),R.list(R.get(v1878,R.num("0")),v1879,R.get(v1878,R.num("2"))))
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_load_packages") end)
v1560["project_load_packages"] = v1595
v1596 = R.fn("proj_hex32",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v1880 = R.patternArg(A,K,0,"n")

do
local v1881 = ""
local v1882 = R.num("0")
while R.bin("<",v1882,R.num("8")) do
local v1883 = R.bin("%",v1880,R.num("16"))
v1881 = R.assign(v1881,R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v1883,R.num("1")),R.bin("+",v1883,R.num("1"))),v1881))
v1880 = R.assign(v1880,R.bin("/",R.bin("-",v1880,v1883),R.num("16")))
v1882 = R.assign(v1882,R.bin("+",v1882,R.num("1")))
end
do return v1881 end

end
return R.None
end end
error("no matching clause for proj_hex32") end)
v1560["proj_hex32"] = v1596
v1597 = R.fn("proj_hash_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1884 = R.patternArg(A,K,0,"s")

do
local v1885 = R.num("5381")
local v1886 = R.num("1")
local v1887 = R.call(P["len"],v1884)
while R.bin("<=",v1886,v1887) do
v1885 = R.assign(v1885,R.bin("%",R.bin("+",R.bin("*",v1885,R.num("33")),R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1884,v1886)),R.num("2147483648")))
v1886 = R.assign(v1886,R.bin("+",v1886,R.num("1")))
end
do return R.call(v1596,v1885) end

end
return R.None
end end
error("no matching clause for proj_hash_text") end)
v1560["proj_hash_text"] = v1597
v1598 = R.fn("proj_sorted_strings",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v1888 = R.patternArg(A,K,0,"items")

do
local v1889 = R.list()
for v1890 in R.iter(v1888) do
if true then
local v1891 = v1890

R.call(P["push_back"],v1889,v1891)
end end
local v1892 = R.list()
while R.bin(">",R.call(P["len"],v1889),R.num("0")) do
local v1893 = R.num("0")
local v1894 = R.num("1")
while R.bin("<",v1894,R.call(P["len"],v1889)) do
if R.bin("<",R.get(v1889,v1894),R.get(v1889,v1893)) then
v1893 = R.assign(v1893,v1894)
end
v1894 = R.assign(v1894,R.bin("+",v1894,R.num("1")))
end
R.call(P["push_back"],v1892,R.get(v1889,v1893))
R.call(P["remove"],v1889,v1893)
end
do return v1892 end

end
return R.None
end end
error("no matching clause for proj_sorted_strings") end)
v1560["proj_sorted_strings"] = v1598
v1599 = R.fn("proj_hash_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1895 = R.patternArg(A,K,0,"name")

do
do return ((((R.bin("==",v1895,".git") or R.bin("==",v1895,"simp.lock")) or R.bin("==",v1895,"vendor")) or R.bin("==",v1895,"dist")) or R.bin("==",v1895,"target")) end

end
return R.None
end end
error("no matching clause for proj_hash_ignored") end)
v1560["proj_hash_ignored"] = v1599
v1600 = R.fn("proj_is_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1896 = R.patternArg(A,K,0,"name")

do
do return ((R.call(v1599,v1896) or R.bin("==",v1896,".simp")) or R.call(v1561,v1896,".simp-")) end

end
return R.None
end end
error("no matching clause for proj_is_ignored") end)
v1560["proj_is_ignored"] = v1600
v1601 = R.fn("proj_tree_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir"},false,false) then
local v1897 = R.patternArg(A,K,0,"dir")

do
local v1898 = R.list()
R.call(v1602,v1897,"",v1898)
do return R.call(R["sha256"],R.call(P["join"],v1898,"")) end

end
return R.None
end end
error("no matching clause for proj_tree_hash") end)
v1560["proj_tree_hash"] = v1601
v1602 = R.fn("proj_tree_hash_walk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","base","out"},false,false) then
local v1899 = R.patternArg(A,K,0,"dir")
local v1900 = R.patternArg(A,K,1,"base")
local v1901 = R.patternArg(A,K,2,"out")

do
for v1902 in R.iter(R.call(v1598,R.call(R["list_dir"],v1899))) do
if true then
local v1903 = v1902

if (not R.call(v1599,v1903)) then
local v1904 = R.bin("+",R.bin("+",v1899,"/"),v1903)
local v1905 = v1903
if R.bin("!=",v1900,"") then
v1905 = R.assign(v1905,R.bin("+",R.bin("+",v1900,"/"),v1903))
end
local v1906 = R.call(P["read_file"],v1904)
if R.call(P["is_err"],v1906) then
R.call(v1602,v1904,v1905,v1901)
else
R.call(P["push_back"],v1901,R.bin("+",R.bin("+",v1905,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("0"))),R.call(R["sha256"],R.call(P["unwrap"],v1906),true)))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_tree_hash_walk") end)
v1560["proj_tree_hash_walk"] = v1602
v1603 = R.fn("proj_collect_file_hashes",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","base","out"},false,false) then
local v1907 = R.patternArg(A,K,0,"dir")
local v1908 = R.patternArg(A,K,1,"base")
local v1909 = R.patternArg(A,K,2,"out")

do
for v1910 in R.iter(R.call(v1598,R.call(R["list_dir"],v1907))) do
if true then
local v1911 = v1910

if (not R.call(v1600,v1911)) then
local v1912 = R.bin("+",R.bin("+",v1907,"/"),v1911)
local v1913 = v1911
if R.bin("!=",v1908,"") then
v1913 = R.assign(v1913,R.bin("+",R.bin("+",v1908,"/"),v1911))
end
local v1914 = R.call(P["read_file"],v1912)
if R.call(P["is_err"],v1914) then
R.call(v1603,v1912,v1913,v1909)
else
R.call(P["push_back"],v1909,R.list(v1913,R.call(R["sha256"],R.call(P["unwrap"],v1914))))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_collect_file_hashes") end)
v1560["proj_collect_file_hashes"] = v1603
v1604 = R.fn("proj_copy_tree",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dst"},false,false) then
local v1915 = R.patternArg(A,K,0,"src")
local v1916 = R.patternArg(A,K,1,"dst")

do
R.call(R["make_dir"],v1916)
for v1917 in R.iter(R.call(R["list_dir"],v1915)) do
if true then
local v1918 = v1917

if (not R.call(v1600,v1918)) then
local v1919 = R.bin("+",R.bin("+",v1915,"/"),v1918)
local v1920 = R.bin("+",R.bin("+",v1916,"/"),v1918)
local v1921 = R.call(P["read_file"],v1919)
if R.call(P["is_err"],v1921) then
R.call(v1604,v1919,v1920)
else
R.call(P["unwrap"],R.call(P["write_file"],v1920,R.call(P["unwrap"],v1921)))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_copy_tree") end)
v1560["proj_copy_tree"] = v1604
v1605 = R.fn("proj_pair_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pairs","key"},false,false) then
local v1922 = R.patternArg(A,K,0,"pairs")
local v1923 = R.patternArg(A,K,1,"key")

do
for v1924 in R.iter(v1922) do
if true then
local v1925 = v1924

if R.bin("==",R.get(v1925,R.num("0")),v1923) then
do return R.get(v1925,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for proj_pair_find") end)
v1560["proj_pair_find"] = v1605
v1606 = R.fn("proj_hash_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"hashes","repo","version"},false,false) then
local v1926 = R.patternArg(A,K,0,"hashes")
local v1927 = R.patternArg(A,K,1,"repo")
local v1928 = R.patternArg(A,K,2,"version")

do
for v1929 in R.iter(v1926) do
if true then
local v1930 = v1929

if R.bin("==",R.get(v1930,R.num("0")),v1927) then
for v1931 in R.iter(R.get(v1930,R.num("1"))) do
if true then
local v1932 = v1931

if R.bin("==",R.get(v1932,R.num("0")),v1928) then
do return R.get(v1932,R.num("1")) end
end
end end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for proj_hash_find") end)
v1560["proj_hash_find"] = v1606
v1607 = R.fn("proj_env_value",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1933 = R.patternArg(A,K,0,"name")

do
local v1934 = R.call(P["env"],v1933)
if R.call(P["is_some"],v1934) then
do return R.call(P["unwrap"],v1934) end
end
do return "" end

end
return R.None
end end
error("no matching clause for proj_env_value") end)
v1560["proj_env_value"] = v1607
v1608 = R.fn("proj_cache_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v1935 = R.call(v1607,"SIMP_CACHE")
if R.bin("==",v1935,"") then
local v1936 = R.call(v1607,"HOME")
if R.bin("!=",v1936,"") then
v1935 = R.assign(v1935,R.bin("+",v1936,"/.cache/simp/mod"))
else
v1935 = R.assign(v1935,".simp-cache/mod")
end
end
if (not R.call(v1561,v1935,"/")) then
v1935 = R.assign(v1935,R.bin("+",R.bin("+",R.call(R["cwd"]),"/"),v1935))
end
do return v1935 end

end
return R.None
end end
error("no matching clause for proj_cache_root") end)
v1560["proj_cache_root"] = v1608
v1609 = R.fn("proj_repo_url",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo"},false,false) then
local v1937 = R.patternArg(A,K,0,"repo")

do
if R.call(v1561,v1937,"github.com/") then
do return R.bin("+","https://",v1937) end
end
if (R.call(v1561,v1937,"https://") or R.call(v1561,v1937,"file:///")) then
do return v1937 end
end
R.call(v295["fail"],R.bin("+","unsupported module URL ",v1937))
do return "" end

end
return R.None
end end
error("no matching clause for proj_repo_url") end)
v1560["proj_repo_url"] = v1609
v1610 = R.fn("proj_valid_version",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"version"},false,false) then
local v1938 = R.patternArg(A,K,0,"version")

do
if (R.bin("<",R.call(P["len"],v1938),R.num("2")) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1938,R.num("1")),R.num("118"))) then
do return false end
end
local v1939 = R.num("2")
local v1940 = false
while R.bin("<=",v1939,R.call(P["len"],v1938)) do
local v1941 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1938,v1939)
if (R.bin(">=",v1941,R.num("48")) and R.bin("<=",v1941,R.num("57"))) then
v1940 = R.assign(v1940,true)
elseif (not (((((R.bin(">=",v1941,R.num("65")) and R.bin("<=",v1941,R.num("90"))) or (R.bin(">=",v1941,R.num("97")) and R.bin("<=",v1941,R.num("122")))) or R.bin("==",v1941,R.num("46"))) or R.bin("==",v1941,R.num("45"))) or R.bin("==",v1941,R.num("43")))) then
do return false end
end
v1939 = R.assign(v1939,R.bin("+",v1939,R.num("1")))
end
do return v1940 end

end
return R.None
end end
error("no matching clause for proj_valid_version") end)
v1560["proj_valid_version"] = v1610
v1611 = R.fn("proj_clean_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir"},false,false) then
local v1942 = R.patternArg(A,K,0,"dir")

do
for v1943 in R.iter(R.call(R["list_dir"],v1942)) do
if true then
local v1944 = v1943

local v1945 = R.bin("+",R.bin("+",v1942,"/"),v1944)
if R.call(v1599,v1944) then
R.call(R["remove_tree"],v1945)
else
local v1946 = R.call(P["read_file"],v1945)
if R.call(P["is_err"],v1946) then
R.call(v1611,v1945)
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_clean_ignored") end)
v1560["proj_clean_ignored"] = v1611
v1612 = R.fn("proj_run",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"cmd","what"},false,false) then
local v1947 = R.patternArg(A,K,0,"cmd")
local v1948 = R.patternArg(A,K,1,"what")

do
local v1949 = R.call(R["run_command"],v1947)
if R.bin("!=",R.get(v1949,R.num("0")),R.num("0")) then
R.call(v295["fail"],R.bin("+",R.bin("+",v1948,": "),R.call(v1563,R.get(v1949,R.num("1")))))
end
do return R.call(v1563,R.get(v1949,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_run") end)
v1560["proj_run"] = v1612
v1613 = R.fn("proj_check_cached_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"entry","src","expected"},false,false) then
local v1950 = R.patternArg(A,K,0,"entry")
local v1951 = R.patternArg(A,K,1,"src")
local v1952 = R.patternArg(A,K,2,"expected")

do
local v1953 = R.call(P["read_file"],R.bin("+",v1950,"/sha256"))
if R.call(P["is_err"],v1953) then
R.call(v295["fail"],"corrupt module cache: missing hash")
end
local v1954 = R.call(v1563,R.call(P["unwrap"],v1953))
local v1955 = R.call(v1601,v1951)
if R.bin("!=",v1954,v1955) then
R.call(v295["fail"],"corrupt module cache: hash mismatch")
end
if (R.bin("!=",v1952,"") and R.bin("!=",v1952,v1955)) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v1952),", got "),v1955))
end
do return R.list(v1951,v1955) end

end
return R.None
end end
error("no matching clause for proj_check_cached_module") end)
v1560["proj_check_cached_module"] = v1613
v1614 = R.fn("proj_fetch_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo","version","expected"},false,false) then
local v1956 = R.patternArg(A,K,0,"repo")
local v1957 = R.patternArg(A,K,1,"version")
local v1958 = R.patternArg(A,K,2,"expected")

do
if (not R.call(v1610,v1957)) then
R.call(v295["fail"],R.bin("+","invalid module version ",v1957))
end
local v1959 = R.call(v1609,v1956)
local v1960 = R.call(R["sha256"],R.bin("+",R.bin("+",v1959,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("0"))),v1957))
local v1961 = R.call(v1608)
R.call(R["make_dir"],v1961)
local v1962 = R.bin("+",R.bin("+",v1961,"/"),v1960)
local v1963 = R.bin("+",v1962,"/src")
if R.call(R["path_exists"],v1962) then
do return R.call(v1613,v1962,v1963,v1958) end
end
local v1964 = R.bin("+",R.bin("+",v1961,"/.fetch-"),v1960)
if R.call(R["path_exists"],v1964) then
R.call(R["remove_tree"],v1964)
end
R.call(R["make_dir"],v1964)
local v1965 = R.bin("+",v1964,"/src")
local v1966 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","git -c core.hooksPath=/dev/null clone --quiet --depth 1 --branch ",R.call(R["shell_quote"],v1957))," --single-branch "),R.call(R["shell_quote"],v1959))," "),R.call(R["shell_quote"],v1965))
local v1967 = R.call(R["run_command"],v1966)
if R.bin("!=",R.get(v1967,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v1964)
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","fetch ",v1956),"@"),v1957),": "),R.call(v1563,R.get(v1967,R.num("1")))))
end
R.call(v1611,v1965)
if R.call(R["path_exists"],R.bin("+",v1965,"/.git")) then
R.call(R["remove_tree"],R.bin("+",v1965,"/.git"))
end
local v1968 = R.call(v1601,v1965)
if (R.bin("!=",v1958,"") and R.bin("!=",v1958,v1968)) then
R.call(R["remove_tree"],v1964)
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v1958),", got "),v1968))
end
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v1964,"/sha256"),v1968))
local v1969 = R.call(R["run_command"],R.bin("+",R.bin("+",R.bin("+","mv ",R.call(R["shell_quote"],v1964))," "),R.call(R["shell_quote"],v1962)))
if R.bin("!=",R.get(v1969,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v1964)
if R.call(R["path_exists"],v1962) then
do return R.call(v1613,v1962,v1963,v1958) end
end
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","cannot install module cache ",v1956),"@"),v1957),": "),R.call(v1563,R.get(v1969,R.num("1")))))
end
do return R.list(v1963,v1968) end

end
return R.None
end end
error("no matching clause for proj_fetch_module") end)
v1560["proj_fetch_module"] = v1614
v1615 = R.fn("proj_lock_get_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lock","repo","version"},false,false) then
local v1970 = R.patternArg(A,K,0,"lock")
local v1971 = R.patternArg(A,K,1,"repo")
local v1972 = R.patternArg(A,K,2,"version")

do
if R.bin("==",v1970,"") then
do return "" end
end
local v1973 = R.bin("+",R.bin("+","\"",v1971),"\": {")
local v1974 = R.call(v1566,v1970,v1973)
if R.bin("<",v1974,R.num("0")) then
do return "" end
end
local v1975 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1970,R.bin("+",v1974,R.call(P["len"],v1973)),R.call(P["len"],v1970))
local v1976 = R.bin("+",R.bin("+","\"",v1972),"\": \"")
local v1977 = R.call(v1566,v1975,v1976)
if R.bin("<",v1977,R.num("0")) then
do return "" end
end
local v1978 = R.bin("+",v1977,R.call(P["len"],v1976))
local v1979 = R.call(v1565,v1975,R.num("34"),v1978)
if R.bin("<",v1979,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1975,v1978,R.bin("-",v1979,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_lock_get_hash") end)
v1560["proj_lock_get_hash"] = v1615
v1616 = R.fn("proj_cmp_num_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"a","b"},false,false) then
local v1980 = R.patternArg(A,K,0,"a")
local v1981 = R.patternArg(A,K,1,"b")

do
local v1982 = R.num("1")
while (R.bin("<",v1982,R.call(P["len"],v1980)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1980,v1982),R.num("48"))) do
v1982 = R.assign(v1982,R.bin("+",v1982,R.num("1")))
end
local v1983 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1980,v1982,R.call(P["len"],v1980))
local v1984 = R.num("1")
while (R.bin("<",v1984,R.call(P["len"],v1981)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1981,v1984),R.num("48"))) do
v1984 = R.assign(v1984,R.bin("+",v1984,R.num("1")))
end
local v1985 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1981,v1984,R.call(P["len"],v1981))
if R.bin("!=",R.call(P["len"],v1983),R.call(P["len"],v1985)) then
if R.bin(">",R.call(P["len"],v1983),R.call(P["len"],v1985)) then
do return R.num("1") end
end
do return R.neg(R.num("1")) end
end
if R.bin("==",v1983,v1985) then
do return R.num("0") end
end
if R.bin(">",v1983,v1985) then
do return R.num("1") end
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_cmp_num_text") end)
v1560["proj_cmp_num_text"] = v1616
v1617 = R.fn("proj_version_gt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"a","b"},false,false) then
local v1986 = R.patternArg(A,K,0,"a")
local v1987 = R.patternArg(A,K,1,"b")

do
if R.bin("==",v1987,"") then
do return true end
end
if R.bin("==",v1986,v1987) then
do return false end
end
local v1988 = v1986
if (R.bin(">",R.call(P["len"],v1988),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1988,R.num("1")),R.num("118"))) then
v1988 = R.assign(v1988,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1988,R.num("2"),R.call(P["len"],v1988)))
end
local v1989 = v1987
if (R.bin(">",R.call(P["len"],v1989),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1989,R.num("1")),R.num("118"))) then
v1989 = R.assign(v1989,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1989,R.num("2"),R.call(P["len"],v1989)))
end
local v1990 = R.call(v1618,v1988)
local v1991 = R.call(v1618,v1989)
local v1992 = R.num("0")
while (R.bin("<",v1992,R.call(P["len"],v1990)) or R.bin("<",v1992,R.call(P["len"],v1991))) do
local v1993 = "0"
local v1994 = "0"
if R.bin("<",v1992,R.call(P["len"],v1990)) then
v1993 = R.assign(v1993,R.get(v1990,v1992))
end
if R.bin("<",v1992,R.call(P["len"],v1991)) then
v1994 = R.assign(v1994,R.get(v1991,v1992))
end
local v1995 = R.call(v1616,v1993,v1994)
if R.bin("!=",v1995,R.num("0")) then
do return R.bin(">",v1995,R.num("0")) end
end
v1992 = R.assign(v1992,R.bin("+",v1992,R.num("1")))
end
do return R.bin(">",v1986,v1987) end

end
return R.None
end end
error("no matching clause for proj_version_gt") end)
v1560["proj_version_gt"] = v1617
v1618 = R.fn("pro_split_ver",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1996 = R.patternArg(A,K,0,"s")

do
local v1997 = R.list()
local v1998 = R.num("1")
local v1999 = R.num("1")
while R.bin("<=",v1999,R.call(P["len"],v1996)) do
local v2000 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1996,v1999)
if (R.bin("==",v2000,R.num("46")) or R.bin("==",v2000,R.num("45"))) then
R.call(P["push_back"],v1997,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1996,v1998,R.bin("-",v1999,R.num("1"))))
v1998 = R.assign(v1998,R.bin("+",v1999,R.num("1")))
end
v1999 = R.assign(v1999,R.bin("+",v1999,R.num("1")))
end
if R.bin("<=",v1998,R.call(P["len"],v1996)) then
R.call(P["push_back"],v1997,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1996,v1998,R.call(P["len"],v1996)))
end
do return v1997 end

end
return R.None
end end
error("no matching clause for pro_split_ver") end)
v1560["pro_split_ver"] = v1618
v1619 = R.fn("proj_record_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"hashes","repo","version","h"},false,false) then
local v2001 = R.patternArg(A,K,0,"hashes")
local v2002 = R.patternArg(A,K,1,"repo")
local v2003 = R.patternArg(A,K,2,"version")
local v2004 = R.patternArg(A,K,3,"h")

do
for v2005 in R.iter(v2001) do
if true then
local v2006 = v2005

if R.bin("==",R.get(v2006,R.num("0")),v2002) then
for v2007 in R.iter(R.get(v2006,R.num("1"))) do
if true then
local v2008 = v2007

if R.bin("==",R.get(v2008,R.num("0")),v2003) then
do return R["None"] end
end
end end
R.call(P["push_back"],R.get(v2006,R.num("1")),R.list(v2003,v2004))
do return R["None"] end
end
end end
R.call(P["push_back"],v2001,R.list(v2002,R.list(R.list(v2003,v2004))))
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_hash") end)
v1560["proj_record_hash"] = v1619
v1620 = R.fn("proj_record_selected",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"selected","repo","version"},false,false) then
local v2009 = R.patternArg(A,K,0,"selected")
local v2010 = R.patternArg(A,K,1,"repo")
local v2011 = R.patternArg(A,K,2,"version")

do
local v2012 = R.call(v1605,v2009,v2010)
if R.bin("==",v2012,"") then
R.call(P["push_back"],v2009,R.list(v2010,v2011))
elseif R.call(v1617,v2011,v2012) then
for v2013 in R.iter(v2009) do
if true then
local v2014 = v2013

if R.bin("==",R.get(v2014,R.num("0")),v2010) then
R.set(v2014,R.num("1"),v2011)
end
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_selected") end)
v1560["proj_record_selected"] = v1620
v1621 = R.fn("proj_record_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dirs","repo","dir"},false,false) then
local v2015 = R.patternArg(A,K,0,"dirs")
local v2016 = R.patternArg(A,K,1,"repo")
local v2017 = R.patternArg(A,K,2,"dir")

do
for v2018 in R.iter(v2015) do
if true then
local v2019 = v2018

if R.bin("==",R.get(v2019,R.num("0")),v2016) then
do return R["None"] end
end
end end
R.call(P["push_back"],v2015,R.list(v2016,v2017))
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_dir") end)
v1560["proj_record_dir"] = v1621
v1622 = R.fn("proj_collect_deps",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","local_dirs","selected","hashes","lock_text","locked"},false,false) then
local v2020 = R.patternArg(A,K,0,"root")
local v2021 = R.patternArg(A,K,1,"manifest")
local v2022 = R.patternArg(A,K,2,"local_dirs")
local v2023 = R.patternArg(A,K,3,"selected")
local v2024 = R.patternArg(A,K,4,"hashes")
local v2025 = R.patternArg(A,K,5,"lock_text")
local v2026 = R.patternArg(A,K,6,"locked")

do
local v2027 = R.list()
for v2028 in R.iter(R.get(v2021,R.num("1"))) do
if true then
local v2029 = v2028

R.call(P["push_back"],v2027,v2029)
end end
local v2030 = R.list()
local v2031 = R.list()
local v2032 = R.num("0")
while R.bin("<",v2032,R.call(P["len"],v2027)) do
local v2033 = R.get(v2027,v2032)
local v2034 = R.get(v2033,R.num("0"))
local v2035 = R.get(v2033,R.num("1"))
local v2036 = R.get(v2033,R.num("2"))
local v2037 = R.get(v2033,R.num("3"))
if R.bin("==",v2035,"") then
R.call(v295["fail"],R.bin("+",R.bin("+","dependency ",v2034)," has no git repository"))
end
if R.bin("==",v2036,"") then
R.call(v295["fail"],R.bin("+",R.bin("+","dependency ",v2034)," has no version"))
end
local v2038 = R.bin("+",R.bin("+",v2035,"@"),v2036)
if R.bin("==",R.call(v1605,v2030,v2038),"") then
R.call(P["push_back"],v2030,R.list(v2038,"1"))
local v2039 = ""
if v2026 then
v2039 = R.assign(v2039,R.call(v1615,v2025,v2035,v2036))
if R.bin("==",v2039,"") then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","simp.lock missing ",v2035),"@"),v2036))
end
end
local v2040 = R.call(v1579,v2022,v2035)
local v2041 = ""
if R.bin("!=",v2040,"") then
v2041 = R.assign(v2041,R.call(v1601,v2040))
if (R.bin("!=",v2039,"") and R.bin("!=",v2039,v2041)) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v2039),", got "),v2041))
end
else
local v2042 = R.call(v1614,v2035,v2036,v2039)
v2040 = R.assign(v2040,R.get(v2042,R.num("0")))
v2041 = R.assign(v2041,R.get(v2042,R.num("1")))
end
R.call(v1621,v2031,v2035,v2040)
R.call(v1620,v2023,v2035,v2036)
R.call(v1619,v2024,v2035,v2036,v2041)
local v2043 = R.call(v1573,v2040)
if R.bin(">",R.call(P["len"],v2043),R.num("0")) then
for v2044 in R.iter(R.get(v2043,R.num("1"))) do
if true then
local v2045 = v2044

R.call(P["push_back"],v2027,v2045)
end end
end
end
v2032 = R.assign(v2032,R.bin("+",v2032,R.num("1")))
end
do return R.list(v2023,v2024,v2031) end

end
return R.None
end end
error("no matching clause for proj_collect_deps") end)
v1560["proj_collect_deps"] = v1622
v1623 = R.fn("proj_build_lock",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","selected","hashes"},false,false) then
local v2046 = R.patternArg(A,K,0,"root")
local v2047 = R.patternArg(A,K,1,"manifest")
local v2048 = R.patternArg(A,K,2,"selected")
local v2049 = R.patternArg(A,K,3,"hashes")

do
local v2050 = R.call(R["sha256"],R.call(v1576,v2046))
local v2051 = R.list()
for v2052 in R.iter(v2048) do
if true then
local v2053 = v2052

R.call(P["push_back"],v2051,R.get(v2053,R.num("0")))
end end
v2051 = R.assign(v2051,R.call(v1598,v2051))
local v2054 = R.list("{","  \"format\": 1,",R.bin("+",R.bin("+","  \"root\": \"",v2050),"\","))
if R.bin("==",R.call(P["len"],v2051),R.num("0")) then
R.call(P["push_back"],v2054,"  \"selected\": {},")
else
R.call(P["push_back"],v2054,"  \"selected\": {")
local v2055 = R.num("0")
while R.bin("<",v2055,R.call(P["len"],v2051)) do
local v2056 = R.get(v2051,v2055)
local v2057 = ","
if R.bin("==",v2055,R.bin("-",R.call(P["len"],v2051),R.num("1"))) then
v2057 = R.assign(v2057,"")
end
R.call(P["push_back"],v2054,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","    \"",v2056),"\": \""),R.call(v1605,v2048,v2056)),"\""),v2057))
v2055 = R.assign(v2055,R.bin("+",v2055,R.num("1")))
end
R.call(P["push_back"],v2054,"  },")
end
local v2058 = R.list()
for v2059 in R.iter(v2049) do
if true then
local v2060 = v2059

R.call(P["push_back"],v2058,R.get(v2060,R.num("0")))
end end
v2058 = R.assign(v2058,R.call(v1598,v2058))
if R.bin("==",R.call(P["len"],v2058),R.num("0")) then
R.call(P["push_back"],v2054,"  \"hashes\": {}")
else
R.call(P["push_back"],v2054,"  \"hashes\": {")
local v2061 = R.num("0")
while R.bin("<",v2061,R.call(P["len"],v2058)) do
local v2062 = R.get(v2058,v2061)
local v2063 = ","
if R.bin("==",v2061,R.bin("-",R.call(P["len"],v2058),R.num("1"))) then
v2063 = R.assign(v2063,"")
end
R.call(P["push_back"],v2054,R.bin("+",R.bin("+","    \"",v2062),"\": {"))
local v2064 = R.list()
for v2065 in R.iter(v2049) do
if true then
local v2066 = v2065

if R.bin("==",R.get(v2066,R.num("0")),v2062) then
for v2067 in R.iter(R.get(v2066,R.num("1"))) do
if true then
local v2068 = v2067

R.call(P["push_back"],v2064,R.get(v2068,R.num("0")))
end end
end
end end
v2064 = R.assign(v2064,R.call(v1598,v2064))
local v2069 = R.num("0")
while R.bin("<",v2069,R.call(P["len"],v2064)) do
local v2070 = R.get(v2064,v2069)
local v2071 = ","
if R.bin("==",v2069,R.bin("-",R.call(P["len"],v2064),R.num("1"))) then
v2071 = R.assign(v2071,"")
end
local v2072 = R.call(v1606,v2049,v2062,v2070)
R.call(P["push_back"],v2054,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","      \"",v2070),"\": \""),v2072),"\""),v2071))
v2069 = R.assign(v2069,R.bin("+",v2069,R.num("1")))
end
R.call(P["push_back"],v2054,R.bin("+","    }",v2063))
v2061 = R.assign(v2061,R.bin("+",v2061,R.num("1")))
end
R.call(P["push_back"],v2054,"  }")
end
R.call(P["push_back"],v2054,"}")
do return R.bin("+",R.call(P["join"],v2054,"\n"),"\n") end

end
return R.None
end end
error("no matching clause for proj_build_lock") end)
v1560["proj_build_lock"] = v1623
v1624 = R.fn("project_sync",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","locked"},false,false) then
local v2073 = R.patternArg(A,K,0,"root")
local v2074 = R.patternArg(A,K,1,"locked")

do
local v2075 = R.call(v1573,v2073)
if R.bin("==",R.call(P["len"],v2075),R.num("0")) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v2073))
end
local v2076 = R.call(v1581,v2073,v2075)
local v2077 = R.bin("+",v2073,"/simp.lock")
local v2078 = R.call(P["read_file"],v2077)
local v2079 = ""
if (not R.call(P["is_err"],v2078)) then
v2079 = R.assign(v2079,R.call(P["unwrap"],v2078))
end
local v2080 = R.list()
local v2081 = R.list()
local v2082 = R.call(v1622,v2073,v2075,v2076,v2080,v2081,v2079,v2074)
v2080 = R.assign(v2080,R.get(v2082,R.num("0")))
v2081 = R.assign(v2081,R.get(v2082,R.num("1")))
local v2083 = R.call(v1623,v2073,v2075,v2080,v2081)
if v2074 then
if R.bin("==",v2079,"") then
R.call(v295["fail"],"simp.lock is missing")
end
if R.bin("!=",v2079,v2083) then
R.call(v295["fail"],"simp.lock differs from resolved graph")
end
do return R["None"] end
end
if R.bin("!=",v2079,v2083) then
R.call(P["unwrap"],R.call(P["write_file"],v2077,v2083))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_sync") end)
v1560["project_sync"] = v1624
v1625 = R.fn("project_init",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","module"},false,false) then
local v2084 = R.patternArg(A,K,0,"root")
local v2085 = R.patternArg(A,K,1,"module")

do
if R.call(R["path_exists"],R.bin("+",v2084,"/simp.toml")) then
R.call(v295["fail"],R.bin("+","simp.toml already exists in ",v2084))
end
if R.bin("==",v2085,"") then
R.call(v295["fail"],"module path must not be empty")
end
R.call(R["make_dir"],v2084)
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2084,"/simp.toml"),R.bin("+",R.bin("+","module = \"",v2085),"\"\ntarget = \"luajit\"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_init") end)
v1560["project_init"] = v1625
v1626 = R.fn("proj_dep_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","repo","version","kind","entry"},false,false) then
local v2086 = R.patternArg(A,K,0,"alias")
local v2087 = R.patternArg(A,K,1,"repo")
local v2088 = R.patternArg(A,K,2,"version")
local v2089 = R.patternArg(A,K,3,"kind")
local v2090 = R.patternArg(A,K,4,"entry")

do
local v2091 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v2086," = { git = \""),v2087),"\", version = \""),v2088),"\"")
if R.bin("!=",v2089,"") then
v2091 = R.assign(v2091,R.bin("+",R.bin("+",R.bin("+",v2091,", kind = \""),v2089),"\""))
end
if R.bin("!=",v2090,"") then
v2091 = R.assign(v2091,R.bin("+",R.bin("+",R.bin("+",v2091,", entry = \""),v2090),"\""))
end
do return R.bin("+",v2091," }") end

end
return R.None
end end
error("no matching clause for proj_dep_line") end)
v1560["proj_dep_line"] = v1626
v1627 = R.fn("project_add_dependency",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","alias","repo","version","kind","entry"},false,false) then
local v2092 = R.patternArg(A,K,0,"root")
local v2093 = R.patternArg(A,K,1,"alias")
local v2094 = R.patternArg(A,K,2,"repo")
local v2095 = R.patternArg(A,K,3,"version")
local v2096 = R.patternArg(A,K,4,"kind")
local v2097 = R.patternArg(A,K,5,"entry")

do
local v2098 = R.bin("+",v2092,"/simp.toml")
local v2099 = R.call(P["read_file"],v2098)
if R.call(P["is_err"],v2099) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v2092))
end
local v2100 = R.call(v1564,R.call(P["unwrap"],v2099))
local v2101 = R.call(v1626,v2093,v2094,v2095,v2096,v2097)
local v2102 = R.neg(R.num("1"))
local v2103 = R.call(P["len"],v2100)
local v2104 = R.num("0")
while R.bin("<",v2104,R.call(P["len"],v2100)) do
local v2105 = R.call(v1563,R.get(v2100,v2104))
if (R.bin(">",R.call(P["len"],v2105),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2105,R.num("1"),R.num("1")),"[")) then
local v2106 = R.call(v1565,v2105,R.num("93"),R.num("2"))
local v2107 = ""
if R.bin(">",v2106,R.num("0")) then
v2107 = R.assign(v2107,R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2105,R.num("2"),R.bin("-",v2106,R.num("1")))))
end
if (R.bin(">=",v2102,R.num("0")) and R.bin("==",v2103,R.call(P["len"],v2100))) then
v2103 = R.assign(v2103,v2104)
end
if R.bin("==",v2107,"dependencies") then
v2102 = R.assign(v2102,v2104)
end
end
v2104 = R.assign(v2104,R.bin("+",v2104,R.num("1")))
end
if R.bin("<",v2102,R.num("0")) then
local v2108 = R.list()
for v2109 in R.iter(v2100) do
if true then
local v2110 = v2109

R.call(P["push_back"],v2108,v2110)
end end
if (R.bin(">",R.call(P["len"],v2108),R.num("0")) and R.bin("!=",R.call(v1563,R.get(v2108,R.bin("-",R.call(P["len"],v2108),R.num("1")))),"")) then
R.call(P["push_back"],v2108,"")
end
R.call(P["push_back"],v2108,"[dependencies]")
R.call(P["push_back"],v2108,v2101)
R.call(P["unwrap"],R.call(P["write_file"],v2098,R.bin("+",R.call(P["join"],v2108,"\n"),"\n")))
do return R["None"] end
end
local v2111 = R.neg(R.num("1"))
local v2112 = R.bin("+",v2102,R.num("1"))
while (R.bin("<",v2112,v2103) and R.bin("<",v2111,R.num("0"))) do
local v2113 = R.call(v1563,R.get(v2100,v2112))
if (R.bin(">",R.call(P["len"],v2113),R.num("0")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2113,R.num("1"),R.num("1")),"#")) then
local v2114 = R.call(v1565,v2113,R.num("61"),R.num("1"))
if (R.bin(">",v2114,R.num("0")) and R.bin("==",R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2113,R.num("1"),R.bin("-",v2114,R.num("1")))),v2093)) then
v2111 = R.assign(v2111,v2112)
end
end
v2112 = R.assign(v2112,R.bin("+",v2112,R.num("1")))
end
local v2115 = R.list()
v2104 = R.assign(v2104,R.num("0"))
while R.bin("<",v2104,R.call(P["len"],v2100)) do
if (R.bin("<",v2111,R.num("0")) and R.bin("==",v2104,v2103)) then
R.call(P["push_back"],v2115,v2101)
end
if R.bin("==",v2104,v2111) then
R.call(P["push_back"],v2115,v2101)
else
R.call(P["push_back"],v2115,R.get(v2100,v2104))
end
v2104 = R.assign(v2104,R.bin("+",v2104,R.num("1")))
end
if (R.bin("<",v2111,R.num("0")) and R.bin("==",v2103,R.call(P["len"],v2100))) then
R.call(P["push_back"],v2115,v2101)
end
R.call(P["unwrap"],R.call(P["write_file"],v2098,R.bin("+",R.call(P["join"],v2115,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_add_dependency") end)
v1560["project_add_dependency"] = v1627
v1628 = R.fn("proj_collect_use_roots",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","used"},false,false) then
local v2116 = R.patternArg(A,K,0,"dir")
local v2117 = R.patternArg(A,K,1,"used")

do
for v2118 in R.iter(R.call(R["list_dir"],v2116)) do
if true then
local v2119 = v2118

local v2120 = R.bin("+",R.bin("+",v2116,"/"),v2119)
local v2121 = R.call(P["read_file"],v2120)
if R.call(P["is_err"],v2121) then
R.call(v1628,v2120,v2117)
elseif ((R.call(v1561,v2119,"") and R.bin(">=",R.call(P["len"],v2119),R.num("5"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2119,R.bin("-",R.call(P["len"],v2119),R.num("4")),R.call(P["len"],v2119)),".simp")) then
for v2122 in R.iter(R.call(v1564,R.call(P["unwrap"],v2121))) do
if true then
local v2123 = v2122

local v2124 = R.call(v1563,v2123)
if R.call(v1561,v2124,"use ") then
local v2125 = R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2124,R.num("5"),R.call(P["len"],v2124)))
local v2126 = R.num("1")
while (R.bin("<=",v2126,R.call(P["len"],v2125)) and ((((R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2125,v2126),R.num("48")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2125,v2126),R.num("57"))) or (R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2125,v2126),R.num("65")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2125,v2126),R.num("90")))) or (R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2125,v2126),R.num("97")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2125,v2126),R.num("122")))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2125,v2126),R.num("95")))) do
v2126 = R.assign(v2126,R.bin("+",v2126,R.num("1")))
end
local v2127 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2125,R.num("1"),R.bin("-",v2126,R.num("1")))
if (R.bin("!=",v2127,"") and (not R.call(v1562,v2117,v2127))) then
R.call(P["push_back"],v2117,v2127)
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
v1560["proj_collect_use_roots"] = v1628
v1629 = R.fn("project_tidy",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2128 = R.patternArg(A,K,0,"root")

do
local v2129 = R.call(v1573,v2128)
if R.bin("==",R.call(P["len"],v2129),R.num("0")) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v2128))
end
local v2130 = R.list()
R.call(v1628,R.bin("+",v2128,"/src"),v2130)
local v2131 = R.bin("+",v2128,"/simp.toml")
local v2132 = R.call(P["read_file"],v2131)
if R.call(P["is_err"],v2132) then
do return R["None"] end
end
local v2133 = R.call(v1564,R.call(P["unwrap"],v2132))
local v2134 = R.list()
local v2135 = false
for v2136 in R.iter(v2133) do
if true then
local v2137 = v2136

local v2138 = R.call(v1563,v2137)
if (R.bin(">",R.call(P["len"],v2138),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2138,R.num("1"),R.num("1")),"[")) then
local v2139 = R.call(v1565,v2138,R.num("93"),R.num("2"))
local v2140 = ""
if R.bin(">",v2139,R.num("0")) then
v2140 = R.assign(v2140,R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2138,R.num("2"),R.bin("-",v2139,R.num("1")))))
end
v2135 = R.assign(v2135,R.bin("==",v2140,"dependencies"))
R.call(P["push_back"],v2134,v2137)
elseif ((v2135 and R.bin(">",R.call(P["len"],v2138),R.num("0"))) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2138,R.num("1"),R.num("1")),"#")) then
local v2141 = R.call(v1565,v2138,R.num("61"),R.num("1"))
if R.bin(">",v2141,R.num("0")) then
local v2142 = R.call(v1563,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2138,R.num("1"),R.bin("-",v2141,R.num("1"))))
if R.call(v1562,v2130,v2142) then
R.call(P["push_back"],v2134,v2137)
end
else
do local unused = R["None"] end
end
else
R.call(P["push_back"],v2134,v2137)
end
end end
R.call(P["unwrap"],R.call(P["write_file"],v2131,R.bin("+",R.call(P["join"],v2134,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_tidy") end)
v1560["project_tidy"] = v1629
v1630 = R.fn("project_vendor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2143 = R.patternArg(A,K,0,"root")

do
R.call(v1624,v2143,true)
local v2144 = R.call(v1573,v2143)
local v2145 = R.call(v1581,v2143,v2144)
local v2146 = R.call(P["unwrap"],R.call(P["read_file"],R.bin("+",v2143,"/simp.lock")))
local v2147 = R.list()
local v2148 = R.list()
local v2149 = R.call(v1622,v2143,v2144,v2145,v2147,v2148,v2146,true)
v2147 = R.assign(v2147,R.get(v2149,R.num("0")))
local v2150 = R.get(v2149,R.num("2"))
local v2151 = R.bin("+",v2143,"/vendor")
if R.call(R["path_exists"],v2151) then
R.call(v295["fail"],R.bin("+","refusing to overwrite existing ",v2151))
end
R.call(R["make_dir"],v2151)
local v2152 = R.list("[packages]")
for v2153 in R.iter(v2147) do
if true then
local v2154 = v2153

local v2155 = R.get(v2154,R.num("0"))
local v2156 = R.get(v2154,R.num("1"))
local v2157 = R.call(v1605,v2150,v2155)
if R.bin("==",v2157,"") then
R.call(v295["fail"],R.bin("+","missing resolved directory for ",v2155))
end
local v2158 = R.call(R["sha256"],v2155)
R.call(v1604,v2157,R.bin("+",R.bin("+",v2151,"/"),v2158))
R.call(P["push_back"],v2152,R.bin("+",R.bin("+","[packages.\"",v2155),"\"]"))
R.call(P["push_back"],v2152,R.bin("+",R.bin("+","dir = \"",v2158),"\""))
R.call(P["push_back"],v2152,R.bin("+",R.bin("+","version = \"",v2156),"\""))
local v2159 = R.list()
R.call(v1603,v2157,"",v2159)
R.call(P["push_back"],v2152,R.bin("+",R.bin("+","[packages.\"",v2155),"\".files]"))
for v2160 in R.iter(v2159) do
if true then
local v2161 = v2160

R.call(P["push_back"],v2152,R.bin("+",R.bin("+",R.bin("+",R.bin("+","\"",R.get(v2161,R.num("0"))),"\" = '"),R.get(v2161,R.num("1"))),"'"))
end end
end end
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2151,"/index.toml"),R.bin("+",R.call(P["join"],v2152,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_vendor") end)
v1560["project_vendor"] = v1630
end
v1 = R.fn("new_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list(R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(R.num("0")),R.list(),R.list(),R.list(),R.list()) end

end
return R.None
end end
error("no matching clause for new_ctx") end)
v2 = R.fn("ctx_digest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","ctx"},false,false) then
local v2162 = R.patternArg(A,K,0,"src")
local v2163 = R.patternArg(A,K,1,"ctx")

do
local v2164 = R.list(v2162)
for v2165 in R.iter(R.get(v2163,R.num("3"))) do
if true then
local v2166 = v2165

if R.bin(">",R.call(P["len"],v2166),R.num("2")) then
R.call(P["push_back"],v2164,R.get(v2166,R.num("2")))
end
end end
if R.bin(">",R.call(P["len"],v2163),R.num("15")) then
for v2167 in R.iter(R.get(v2163,R.num("15"))) do
if true then
local v2168 = v2167

R.call(P["push_back"],v2164,v2168)
end end
end
do return R.call(v1560["proj_hash_text"],R.call(P["join"],v2164,"\n")) end

end
return R.None
end end
error("no matching clause for ctx_digest") end)
v3 = R.fn("json_escape",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2169 = R.patternArg(A,K,0,"s")

do
local v2170 = R.list()
local v2171 = R.num("1")
local v2172 = R.call(P["len"],v2169)
while R.bin("<=",v2171,v2172) do
local v2173 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2169,v2171)
if R.bin("==",v2173,R.num("34")) then
R.call(P["push_back"],v2170,"\\\"")
elseif R.bin("==",v2173,R.num("92")) then
R.call(P["push_back"],v2170,"\\\\")
elseif R.bin("==",v2173,R.num("10")) then
R.call(P["push_back"],v2170,"\\n")
elseif R.bin("==",v2173,R.num("13")) then
R.call(P["push_back"],v2170,"\\r")
elseif R.bin("==",v2173,R.num("9")) then
R.call(P["push_back"],v2170,"\\t")
else
R.call(P["push_back"],v2170,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2169,v2171,v2171))
end
v2171 = R.assign(v2171,R.bin("+",v2171,R.num("1")))
end
do return R.call(P["join"],v2170,"") end

end
return R.None
end end
error("no matching clause for json_escape") end)
v4 = R.fn("build_cache_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"digest","output"},false,false) then
local v2174 = R.patternArg(A,K,0,"digest")
local v2175 = R.patternArg(A,K,1,"output")

do
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","{\"digest\": \"",R.call(v3,v2174)),"\", \"output\": \""),R.call(v3,v2175)),"\"}"),"\n") end

end
return R.None
end end
error("no matching clause for build_cache_content") end)
v5 = R.fn("build_cache_read",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output","digest"},false,false) then
local v2176 = R.patternArg(A,K,0,"root")
local v2177 = R.patternArg(A,K,1,"output")
local v2178 = R.patternArg(A,K,2,"digest")

do
local v2179 = R.call(P["read_file"],R.bin("+",v2176,"/.simp/cache/build.json"))
if R.call(P["is_err"],v2179) then
do return false end
end
local v2180 = R.call(v4,v2178,v2177)
do return (R.bin("==",R.call(P["unwrap"],v2179),v2180) and R.call(R["path_exists"],v2177)) end

end
return R.None
end end
error("no matching clause for build_cache_read") end)
v6 = R.fn("build_cache_write",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output","digest"},false,false) then
local v2181 = R.patternArg(A,K,0,"root")
local v2182 = R.patternArg(A,K,1,"output")
local v2183 = R.patternArg(A,K,2,"digest")

do
R.call(R["make_dir"],R.bin("+",v2181,"/.simp/cache"))
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2181,"/.simp/cache/build.json"),R.call(v4,v2183,v2182)))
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
local v2184 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">=",R.call(P["len"],v2184),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2184,R.bin("-",R.call(P["len"],v2184),R.num("4")),R.call(P["len"],v2184)),".simp")) end

end
return R.None
end end
error("no matching clause for is_simp_file") end)
v9 = R.fn("collect_simp_files",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","out"},false,false) then
local v2185 = R.patternArg(A,K,0,"dir")
local v2186 = R.patternArg(A,K,1,"out")

do
for v2187 in R.iter(R.call(R["list_dir"],v2185)) do
if true then
local v2188 = v2187

if (((((R.bin("!=",v2188,"packages") and R.bin("!=",v2188,"vendor")) and R.bin("!=",v2188,"target")) and R.bin("!=",v2188,"node_modules")) and R.bin("!=",v2188,".git")) and R.bin("!=",v2188,".simp")) then
local v2189 = R.bin("+",R.bin("+",v2185,"/"),v2188)
local v2190 = R.call(P["read_file"],v2189)
if R.call(P["is_err"],v2190) then
R.call(v9,v2189,v2186)
elseif R.call(v8,v2188) then
if (not R.call(v10,v2186,v2189)) then
R.call(P["push_back"],v2186,v2189)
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
local v2191 = R.patternArg(A,K,0,"items")
local v2192 = R.patternArg(A,K,1,"want")

do
for v2193 in R.iter(v2191) do
if true then
local v2194 = v2193

if R.bin("==",v2194,v2192) then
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
local v2195 = R.patternArg(A,K,0,"files")

do
for v2196 in R.iter(v2195) do
if true then
local v2197 = v2196

local v2198 = R.call(P["read_file"],v2197)
if R.call(P["is_err"],v2198) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2197),": "),R.call(R["str"],R.call(P["unwrap_err"],v2198))))
end
R.call(v643["set_lex_file"],v2197)
R.call(v295["set_source_file"],v2197)
local v2199 = R.call(v643["lex"],R.call(P["unwrap"],v2198))
local v2200 = R.list(v2199,R.num("0"),false,R.list())
R.call(v295["parse_program"],v2200)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_all_sources") end)
v12 = R.fn("compile_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v2201 = R.patternArg(A,K,0,"input")
local v2202 = R.patternArg(A,K,1,"output")

do
R.call(v295["parser_clear"])
local v2203 = R.call(P["read_file"],v2201)
if R.call(P["is_err"],v2203) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2201),": "),R.call(R["str"],R.call(P["unwrap_err"],v2203))))
end
local v2204 = R.call(P["unwrap"],v2203)
R.call(v643["set_lex_file"],v2201)
R.call(v295["set_source_file"],v2201)
local v2205 = R.call(v643["lex"],v2204)
local v2206 = R.list(v2205,R.num("0"),false,R.list())
local v2207 = R.call(v295["parse_program"],v2206)
R.call(v7)
local v2208 = R.call(v1)
R.call(v725["resolve_uses"],v2207,R.call(P["path_dirname"],v2201),v2208)
R.call(v7)
local v2209 = R.call(v913["gen_program"],v2207,v2208)
R.call(P["unwrap"],R.call(P["write_file"],v2202,R.bin("+",R.bin("+",R.bin("+",R.call(v1558["runtime_bundle"]),"\n"),v2209),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_file") end)
v13 = R.fn("compile_project",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output"},false,false) then
local v2210 = R.patternArg(A,K,0,"root")
local v2211 = R.patternArg(A,K,1,"output")

do
R.call(v295["parser_clear"])
local v2212 = R.call(v1560["project_manifest"],v2210)
if R.bin("==",R.call(P["len"],v2212),R.num("0")) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v2210))
end
local v2213 = R.call(v1560["project_entry_source"],v2210)
local v2214 = R.bin("+",v2210,"/src/main.simp")
if (not R.call(R["path_exists"],v2214)) then
v2214 = R.assign(v2214,R.bin("+",v2210,"/src/lib.simp"))
end
R.call(v643["set_lex_file"],v2214)
R.call(v295["set_source_file"],v2214)
local v2215 = R.call(v643["lex"],v2213)
local v2216 = R.list(v2215,R.num("0"),false,R.list())
local v2217 = R.call(v295["parse_program"],v2216)
local v2218 = R.call(v1)
R.call(v1560["project_load_packages"],v2210,v2212,v2218)
R.call(v725["resolve_uses"],v2217,R.bin("+",v2210,"/src"),v2218)
R.call(v7)
local v2219 = R.call(v2,v2213,v2218)
if R.call(v5,v2210,v2211,v2219) then
do return R["None"] end
end
local v2220 = R.call(v913["gen_program"],v2217,v2218)
R.call(P["unwrap"],R.call(P["write_file"],v2211,R.bin("+",R.bin("+",R.bin("+",R.call(v1558["runtime_bundle"]),"\n"),v2220),"\n")))
R.call(v6,v2210,v2211,v2219)
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_project") end)
v14 = R.fn("compile_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v2221 = R.patternArg(A,K,0,"input")
local v2222 = R.patternArg(A,K,1,"output")

do
if R.call(v1560["project_is_dir"],v2221) then
R.call(v13,v2221,v2222)
else
R.call(v12,v2221,v2222)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_input") end)
v15 = R.fn("output_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2223 = R.patternArg(A,K,0,"input")

do
if (R.bin(">=",R.call(P["len"],v2223),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2223,R.bin("-",R.call(P["len"],v2223),R.num("4")),R.call(P["len"],v2223)),".simp")) then
do return R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2223,R.num("1"),R.bin("-",R.call(P["len"],v2223),R.num("5"))),".lua") end
end
if R.call(v1560["project_is_dir"],v2223) then
do return R.bin("+",v2223,"/main.lua") end
end
do return R.bin("+",v2223,".lua") end

end
return R.None
end end
error("no matching clause for output_name") end)
v16 = R.fn("check_project_syntax",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v2224 = R.patternArg(A,K,0,"root")
local v2225 = R.patternArg(A,K,1,"manifest")

do
local v2226 = R.list()
if R.call(R["path_exists"],R.bin("+",v2224,"/src")) then
R.call(v9,R.bin("+",v2224,"/src"),v2226)
end
if R.call(R["path_exists"],R.bin("+",v2224,"/lib.simp")) then
if (not R.call(v10,v2226,R.bin("+",v2224,"/lib.simp"))) then
R.call(P["push_back"],v2226,R.bin("+",v2224,"/lib.simp"))
end
end
for v2227 in R.iter(R.get(v2225,R.num("3"))) do
if true then
local v2228 = v2227

local v2229 = R.bin("+",R.bin("+",v2224,"/"),v2228)
if R.call(R["path_exists"],R.bin("+",v2229,"/src")) then
R.call(v9,R.bin("+",v2229,"/src"),v2226)
end
end end
for v2230 in R.iter(R.get(v2225,R.num("2"))) do
if true then
local v2231 = v2230

local v2232 = R.bin("+",R.bin("+",v2224,"/"),R.get(v2231,R.num("1")))
if R.call(R["path_exists"],R.bin("+",v2232,"/src")) then
R.call(v9,R.bin("+",v2232,"/src"),v2226)
end
end end
R.call(v11,v2226)
R.call(v7)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_project_syntax") end)
v17 = R.fn("check_project_semantics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v2233 = R.patternArg(A,K,0,"root")
local v2234 = R.patternArg(A,K,1,"manifest")

do
R.call(v295["parser_clear"])
local v2235 = R.call(v1560["project_entry_source"],v2233)
local v2236 = R.bin("+",v2233,"/src/main.simp")
if (not R.call(R["path_exists"],v2236)) then
v2236 = R.assign(v2236,R.bin("+",v2233,"/src/lib.simp"))
end
R.call(v643["set_lex_file"],v2236)
R.call(v295["set_source_file"],v2236)
local v2237 = R.call(v643["lex"],v2235)
local v2238 = R.list(v2237,R.num("0"),false,R.list())
local v2239 = R.call(v295["parse_program"],v2238)
local v2240 = R.call(v1)
R.call(v1560["project_load_packages"],v2233,v2234,v2240)
R.call(v725["resolve_uses"],v2239,R.bin("+",v2233,"/src"),v2240)
R.call(v7)
R.call(v913["gen_program"],v2239,v2240)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_project_semantics") end)
v18 = R.fn("check_single_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2241 = R.patternArg(A,K,0,"input")

do
R.call(v295["parser_clear"])
R.call(v11,R.list(v2241))
R.call(v7)
R.call(v295["parser_clear"])
local v2242 = R.call(P["read_file"],v2241)
if R.call(P["is_err"],v2242) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2241),": "),R.call(R["str"],R.call(P["unwrap_err"],v2242))))
end
R.call(v643["set_lex_file"],v2241)
R.call(v295["set_source_file"],v2241)
local v2243 = R.call(v643["lex"],R.call(P["unwrap"],v2242))
local v2244 = R.list(v2243,R.num("0"),false,R.list())
local v2245 = R.call(v295["parse_program"],v2244)
local v2246 = R.call(v1)
R.call(v725["resolve_uses"],v2245,R.call(P["path_dirname"],v2241),v2246)
R.call(v7)
R.call(v913["gen_program"],v2245,v2246)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_single_file") end)
v19 = R.fn("check_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2247 = R.patternArg(A,K,0,"input")

do
if R.call(v1560["project_is_dir"],v2247) then
local v2248 = R.call(v1560["project_manifest"],v2247)
R.call(v295["parser_clear"])
R.call(v16,v2247,v2248)
R.call(v17,v2247,v2248)
else
local v2249 = R.call(P["path_dirname"],v2247)
if R.bin("==",R.call(P["path_basename"],v2249),"src") then
local v2250 = R.call(P["path_dirname"],v2249)
if R.call(v1560["project_is_dir"],v2250) then
local v2251 = R.call(v1560["project_manifest"],v2250)
R.call(v295["parser_clear"])
R.call(v16,v2250,v2251)
R.call(v17,v2250,v2251)
do return R["None"] end
end
end
R.call(v18,v2247)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_input") end)
v20 = R.fn("run_build_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v2252 = R.patternArg(A,K,0,"args")

do
local v2253 = ""
local v2254 = R.list()
local v2255 = R.num("0")
while R.bin("<",v2255,R.call(P["len"],v2252)) do
local v2256 = R.get(v2252,v2255)
if (R.bin("==",v2256,"-o") or R.bin("==",v2256,"--output")) then
if R.bin(">=",R.bin("+",v2255,R.num("1")),R.call(P["len"],v2252)) then
R.call(v295["fail"],R.bin("+","missing output path after ",v2256))
end
v2253 = R.assign(v2253,R.get(v2252,R.bin("+",v2255,R.num("1"))))
v2255 = R.assign(v2255,R.bin("+",v2255,R.num("2")))
elseif (R.bin("==",v2256,"--bundle") or R.bin("==",v2256,"--locked")) then
v2255 = R.assign(v2255,R.bin("+",v2255,R.num("1")))
elseif (R.bin(">",R.call(P["len"],v2256),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2256,R.num("1"),R.num("2")),"--")) then
v2255 = R.assign(v2255,R.bin("+",v2255,R.num("1")))
else
R.call(P["push_back"],v2254,v2256)
v2255 = R.assign(v2255,R.bin("+",v2255,R.num("1")))
end
end
local v2257 = "."
if R.bin(">",R.call(P["len"],v2254),R.num("1")) then
R.call(v295["fail"],"usage: simpc build [--bundle] [-o OUTPUT] [INPUT]")
end
if R.bin("==",R.call(P["len"],v2254),R.num("1")) then
v2257 = R.assign(v2257,R.get(v2254,R.num("0")))
end
if R.bin("==",v2253,"") then
v2253 = R.assign(v2253,R.call(v15,v2257))
end
R.call(v14,v2257,v2253)
do return R["None"] end

end
return R.None
end end
error("no matching clause for run_build_cli") end)
v21 = R.fn("split_at_version",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"spec"},false,false) then
local v2258 = R.patternArg(A,K,0,"spec")

do
local v2259 = R.call(P["len"],v2258)
while (R.bin(">=",v2259,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2258,v2259),R.num("64"))) do
v2259 = R.assign(v2259,R.bin("-",v2259,R.num("1")))
end
if (R.bin("<=",v2259,R.num("1")) or R.bin("==",v2259,R.call(P["len"],v2258))) then
R.call(v295["fail"],"expected REPO@v1.2.3")
end
do return R.list(R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2258,R.num("1"),R.bin("-",v2259,R.num("1"))),R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2258,R.bin("+",v2259,R.num("1")),R.call(P["len"],v2258))) end

end
return R.None
end end
error("no matching clause for split_at_version") end)
v22 = R.fn("repo_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo"},false,false) then
local v2260 = R.patternArg(A,K,0,"repo")

do
local v2261 = R.call(P["len"],v2260)
while (R.bin(">=",v2261,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2260,v2261),R.num("47"))) do
v2261 = R.assign(v2261,R.bin("-",v2261,R.num("1")))
end
local v2262 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2260,R.bin("+",v2261,R.num("1")),R.call(P["len"],v2260))
if (R.bin(">=",R.call(P["len"],v2262),R.num("4")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2262,R.bin("-",R.call(P["len"],v2262),R.num("3")),R.call(P["len"],v2262)),".git")) then
v2262 = R.assign(v2262,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2262,R.num("1"),R.bin("-",R.call(P["len"],v2262),R.num("4"))))
end
if R.bin("==",R.call(P["len"],v2262),R.num("0")) then
R.call(v295["fail"],"cannot derive dependency alias")
end
local v2263 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2262,R.num("1"))
if (R.bin(">=",v2263,R.num("97")) and R.bin("<=",v2263,R.num("122"))) then
v2262 = R.assign(v2262,R.bin("+",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.bin("-",v2263,R.num("32"))),R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2262,R.num("2"),R.call(P["len"],v2262))))
end
do return v2262 end

end
return R.None
end end
error("no matching clause for repo_alias") end)
v23 = R.fn("run_add_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v2264 = R.patternArg(A,K,0,"args")

do
local v2265 = ""
local v2266 = ""
local v2267 = ""
local v2268 = R.list()
local v2269 = R.num("0")
while R.bin("<",v2269,R.call(P["len"],v2264)) do
local v2270 = R.get(v2264,v2269)
if (R.bin("==",v2270,"--kind") or R.bin("==",v2270,"--entry")) then
if R.bin(">=",R.bin("+",v2269,R.num("1")),R.call(P["len"],v2264)) then
R.call(v295["fail"],R.bin("+","missing value after ",v2270))
end
if R.bin("==",v2270,"--kind") then
v2266 = R.assign(v2266,R.get(v2264,R.bin("+",v2269,R.num("1"))))
else
v2267 = R.assign(v2267,R.get(v2264,R.bin("+",v2269,R.num("1"))))
end
v2269 = R.assign(v2269,R.bin("+",v2269,R.num("2")))
elseif (R.bin(">",R.call(P["len"],v2270),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2270,R.num("1"),R.num("2")),"--")) then
v2269 = R.assign(v2269,R.bin("+",v2269,R.num("1")))
else
R.call(P["push_back"],v2268,v2270)
v2269 = R.assign(v2269,R.bin("+",v2269,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v2268),R.num("1")) then
local v2271 = R.call(v21,R.get(v2268,R.num("0")))
v2265 = R.assign(v2265,R.call(v22,R.get(v2271,R.num("0"))))
R.call(v1560["project_add_dependency"],".",v2265,R.get(v2271,R.num("0")),R.get(v2271,R.num("1")),v2266,v2267)
elseif R.bin("==",R.call(P["len"],v2268),R.num("2")) then
local v2272 = R.call(v21,R.get(v2268,R.num("1")))
R.call(v1560["project_add_dependency"],".",R.get(v2268,R.num("0")),R.get(v2272,R.num("0")),R.get(v2272,R.num("1")),v2266,v2267)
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
local v2273 = R.call(P["cli_args"])
if R.bin("==",R.call(P["len"],v2273),R.num("0")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua | simpc build [-o OUTPUT] [INPUT] | simpc check [INPUT] | simpc init/sync/tidy/add/vendor")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
if R.bin("==",R.get(v2273,R.num("0")),"build") then
R.call(v20,R.dot(v2273,"slice",P["slice"],R.num("1"),R.call(P["len"],v2273)))
do return R["None"] end
end
if R.bin("==",R.get(v2273,R.num("0")),"check") then
local v2274 = "."
if R.bin(">",R.call(P["len"],v2273),R.num("1")) then
v2274 = R.assign(v2274,R.get(v2273,R.num("1")))
end
R.call(v19,v2274)
do return R["None"] end
end
if R.bin("==",R.get(v2273,R.num("0")),"init") then
if R.bin("!=",R.call(P["len"],v2273),R.num("2")) then
R.call(v295["fail"],"usage: simpc init MODULE")
end
R.call(v1560["project_init"],".",R.get(v2273,R.num("1")))
do return R["None"] end
end
if R.bin("==",R.get(v2273,R.num("0")),"sync") then
local v2275 = false
if (R.bin(">",R.call(P["len"],v2273),R.num("1")) and R.bin("==",R.get(v2273,R.num("1")),"--locked")) then
v2275 = R.assign(v2275,true)
end
R.call(v1560["project_sync"],".",v2275)
do return R["None"] end
end
if R.bin("==",R.get(v2273,R.num("0")),"tidy") then
R.call(v1560["project_tidy"],".")
do return R["None"] end
end
if R.bin("==",R.get(v2273,R.num("0")),"add") then
R.call(v23,R.dot(v2273,"slice",P["slice"],R.num("1"),R.call(P["len"],v2273)))
do return R["None"] end
end
if R.bin("==",R.get(v2273,R.num("0")),"vendor") then
R.call(v1560["project_vendor"],".")
do return R["None"] end
end
if R.bin("==",R.get(v2273,R.num("0")),"-o") then
if R.bin("<",R.call(P["len"],v2273),R.num("3")) then
R.call(v295["fail"],"usage: simpc -o OUTPUT INPUT")
end
R.call(v14,R.get(v2273,R.num("2")),R.get(v2273,R.num("1")))
do return R["None"] end
end
if R.bin("<",R.call(P["len"],v2273),R.num("2")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
R.call(v14,R.get(v2273,R.num("0")),R.get(v2273,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for main") end)
R.call(v24)

end
