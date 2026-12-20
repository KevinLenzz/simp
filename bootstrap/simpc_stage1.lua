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


local D={}
local function foreign(t)
    assert(type(t)=='table','module must export a table')
    return setmetatable({__module=true},{__index=t})
end
do
local v1 = {__module=true}
local v2
v2 = R.fn("is_letter",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v3 = R.patternArg(A,K,0,"c")

do
do return (((R.bin(">=",v3,R.num("65")) and R.bin("<=",v3,R.num("90"))) or (R.bin(">=",v3,R.num("97")) and R.bin("<=",v3,R.num("122")))) or R.bin("==",v3,R.num("95"))) end

end
return R.None
end end
error("no matching clause for is_letter") end)
v1["is_letter"] = v2
local v4
v4 = R.fn("is_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v5 = R.patternArg(A,K,0,"c")

do
do return (R.bin(">=",v5,R.num("48")) and R.bin("<=",v5,R.num("57"))) end

end
return R.None
end end
error("no matching clause for is_digit") end)
v1["is_digit"] = v4
local v6
v6 = R.fn("is_space",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v7 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v7,R.num("32")) or R.bin("==",v7,R.num("9"))) end

end
return R.None
end end
error("no matching clause for is_space") end)
v1["is_space"] = v6
local v8
v8 = R.fn("is_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v9 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v9,R.num("10")) or R.bin("==",v9,R.num("13"))) end

end
return R.None
end end
error("no matching clause for is_newline") end)
v1["is_newline"] = v8
local v10
v10 = R.fn("newline_len",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","i","n"},false,false) then
local v11 = R.patternArg(A,K,0,"src")
local v12 = R.patternArg(A,K,1,"i")
local v13 = R.patternArg(A,K,2,"n")

do
if (((R.bin("<=",v12,v13) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v11,v12),R.num("13"))) and R.bin("<=",R.bin("+",v12,R.num("1")),v13)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v11,R.bin("+",v12,R.num("1"))),R.num("10"))) then
do return R.num("2") end
end
do return R.num("1") end

end
return R.None
end end
error("no matching clause for newline_len") end)
v1["newline_len"] = v10
local v14
v14 = R.fn("lex_at_line_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v15 = R.patternArg(A,K,0,"st")

do
if ((not R.get(v15,R.num("3"))) or R.bin("!=",R.get(v15,R.num("4")),R.num("0"))) then
do return true end
end
local v16 = R.get(v15,R.num("0"))
local v17 = R.get(v15,R.num("2"))
local v18 = R.get(v15,R.num("1"))
local v19 = R.num("0")
while (R.bin("<=",v18,v17) and R.call(v6,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v16,v18))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v16,v18),R.num("9")) then
v19 = R.assign(v19,R.bin("+",v19,R.num("4")))
else
v19 = R.assign(v19,R.bin("+",v19,R.num("1")))
end
v18 = R.assign(v18,R.bin("+",v18,R.num("1")))
end
if R.bin(">",v18,v17) then
R.set(v15,R.num("1"),v18)
do return false end
end
local v20 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v16,v18)
if R.call(v8,v20) then
v18 = R.assign(v18,R.bin("+",v18,R.call(v10,v16,v18,v17)))
R.set(v15,R.num("1"),v18)
do return false end
end
if ((R.bin("==",v20,R.num("47")) and R.bin("<=",R.bin("+",v18,R.num("1")),v17)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v16,R.bin("+",v18,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v18,v17) and (not R.call(v8,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v16,v18)))) do
v18 = R.assign(v18,R.bin("+",v18,R.num("1")))
end
R.set(v15,R.num("1"),v18)
do return false end
end
local v21 = R.get(v15,R.num("6"))
local v22 = R.get(v21,R.bin("-",R.call(P["len"],v21),R.num("1")))
if R.bin(">",v19,v22) then
R.call(P["push_back"],v21,v19)
R.call(P["push_back"],R.get(v15,R.num("5")),R.list("indent",""))
elseif R.bin("<",v19,v22) then
while (R.bin(">",R.call(P["len"],v21),R.num("1")) and R.bin("<",v19,R.get(v21,R.bin("-",R.call(P["len"],v21),R.num("1"))))) do
R.call(P["remove"],v21,R.bin("-",R.call(P["len"],v21),R.num("1")))
R.call(P["push_back"],R.get(v15,R.num("5")),R.list("dedent",""))
end
end
R.set(v15,R.num("1"),v18)
R.set(v15,R.num("3"),false)
do return true end

end
return R.None
end end
error("no matching clause for lex_at_line_start") end)
v1["lex_at_line_start"] = v14
local v23
v23 = R.fn("scan_one",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v24 = R.patternArg(A,K,0,"st")

do
local v25 = R.get(v24,R.num("0"))
local v26 = R.get(v24,R.num("2"))
local v27 = R.get(v24,R.num("1"))
local v28 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v27)
if R.call(v6,v28) then
R.set(v24,R.num("1"),R.bin("+",v27,R.num("1")))
do return R["None"] end
end
if R.call(v8,v28) then
if R.bin("==",R.get(v24,R.num("4")),R.num("0")) then
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("nl","\n"))
R.set(v24,R.num("3"),true)
end
R.set(v24,R.num("1"),R.bin("+",v27,R.call(v10,v25,v27,v26)))
do return R["None"] end
end
if ((R.bin("==",v28,R.num("47")) and R.bin("<=",R.bin("+",v27,R.num("1")),v26)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,R.bin("+",v27,R.num("1"))),R.num("47"))) then
local v29 = v27
while (R.bin("<=",v29,v26) and (not R.call(v8,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v29)))) do
v29 = R.assign(v29,R.bin("+",v29,R.num("1")))
end
R.set(v24,R.num("1"),v29)
do return R["None"] end
end
if ((R.bin("==",v28,R.num("47")) and R.bin("<=",R.bin("+",v27,R.num("1")),v26)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,R.bin("+",v27,R.num("1"))),R.num("42"))) then
local v30 = R.bin("+",v27,R.num("2"))
while (R.bin("<=",R.bin("+",v30,R.num("1")),v26) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v30),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,R.bin("+",v30,R.num("1"))),R.num("47"))))) do
v30 = R.assign(v30,R.bin("+",v30,R.num("1")))
end
R.set(v24,R.num("1"),R.bin("+",v30,R.num("2")))
do return R["None"] end
end
if ((R.bin("==",v28,R.num("40")) and R.bin("<=",R.bin("+",v27,R.num("1")),v26)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,R.bin("+",v27,R.num("1"))),R.num("42"))) then
local v31 = R.bin("+",v27,R.num("2"))
while (R.bin("<=",R.bin("+",v31,R.num("1")),v26) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v31),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,R.bin("+",v31,R.num("1"))),R.num("41"))))) do
v31 = R.assign(v31,R.bin("+",v31,R.num("1")))
end
R.set(v24,R.num("1"),R.bin("+",v31,R.num("2")))
do return R["None"] end
end
if R.bin("==",v28,R.num("34")) then
local v32 = R.bin("+",v27,R.num("1"))
while R.bin("<=",v32,v26) do
local v33 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v32)
if R.bin("==",v33,R.num("92")) then
v32 = R.assign(v32,R.bin("+",v32,R.num("2")))
elseif R.bin("==",v33,R.num("34")) then
v32 = R.assign(v32,R.bin("+",v32,R.num("1")))
break
else
v32 = R.assign(v32,R.bin("+",v32,R.num("1")))
end
end
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("-",v32,R.num("1")))))
R.set(v24,R.num("1"),v32)
do return R["None"] end
end
if R.bin("==",v28,R.num("96")) then
local v34 = R.bin("+",v27,R.num("1"))
while (R.bin("<=",v34,v26) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v34),R.num("96"))) do
v34 = R.assign(v34,R.bin("+",v34,R.num("1")))
end
v34 = R.assign(v34,R.bin("+",v34,R.num("1")))
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("-",v34,R.num("1")))))
R.set(v24,R.num("1"),v34)
do return R["None"] end
end
if R.call(v4,v28) then
local v35 = v27
while (R.bin("<=",v35,v26) and R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v35))) do
v35 = R.assign(v35,R.bin("+",v35,R.num("1")))
end
if ((R.bin("<=",R.bin("+",v35,R.num("1")),v26) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v35),R.num("46"))) and R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,R.bin("+",v35,R.num("1"))))) then
v35 = R.assign(v35,R.bin("+",v35,R.num("1")))
while (R.bin("<=",v35,v26) and R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v35))) do
v35 = R.assign(v35,R.bin("+",v35,R.num("1")))
end
end
if (R.bin("<=",v35,v26) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v35),R.num("101")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v35),R.num("69")))) then
local v36 = R.bin("+",v35,R.num("1"))
if (R.bin("<=",v36,v26) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v36),R.num("43")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v36),R.num("45")))) then
v36 = R.assign(v36,R.bin("+",v36,R.num("1")))
end
if (R.bin("<=",v36,v26) and R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v36))) then
v35 = R.assign(v35,v36)
while (R.bin("<=",v35,v26) and R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v35))) do
v35 = R.assign(v35,R.bin("+",v35,R.num("1")))
end
end
end
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("num",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("-",v35,R.num("1")))))
R.set(v24,R.num("1"),v35)
do return R["None"] end
end
if ((R.bin("==",v28,R.num("64")) and R.bin("<=",R.bin("+",v27,R.num("1")),v26)) and R.call(v2,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,R.bin("+",v27,R.num("1"))))) then
local v37 = R.bin("+",v27,R.num("1"))
while (R.bin("<=",v37,v26) and (R.call(v2,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v37)) or R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v37)))) do
v37 = R.assign(v37,R.bin("+",v37,R.num("1")))
end
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("atom",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("-",v37,R.num("1")))))
R.set(v24,R.num("1"),v37)
do return R["None"] end
end
if ((R.bin("==",v28,R.num("36")) and R.bin("<=",R.bin("+",v27,R.num("1")),v26)) and R.call(v2,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,R.bin("+",v27,R.num("1"))))) then
local v38 = R.bin("+",v27,R.num("1"))
while (R.bin("<=",v38,v26) and (R.call(v2,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v38)) or R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v38)))) do
v38 = R.assign(v38,R.bin("+",v38,R.num("1")))
end
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("-",v38,R.num("1")))))
R.set(v24,R.num("1"),v38)
do return R["None"] end
end
if R.call(v2,v28) then
local v39 = v27
while (R.bin("<=",v39,v26) and (R.call(v2,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v39)) or R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v39)))) do
v39 = R.assign(v39,R.bin("+",v39,R.num("1")))
end
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("-",v39,R.num("1")))))
R.set(v24,R.num("1"),v39)
do return R["None"] end
end
local v40 = ""
if R.bin("<=",R.bin("+",v27,R.num("2")),v26) then
v40 = R.assign(v40,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("+",v27,R.num("2"))))
end
if R.bin("==",v40,"...") then
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("op",v40))
R.set(v24,R.num("1"),R.bin("+",v27,R.num("3")))
do return R["None"] end
end
local v41 = ""
if R.bin("<=",R.bin("+",v27,R.num("1")),v26) then
v41 = R.assign(v41,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("+",v27,R.num("1"))))
end
if ((((((((((((((R.bin("==",v41,":=") or R.bin("==",v41,"=>")) or R.bin("==",v41,"==")) or R.bin("==",v41,"!=")) or R.bin("==",v41,">=")) or R.bin("==",v41,"<=")) or R.bin("==",v41,"&&")) or R.bin("==",v41,"||")) or R.bin("==",v41,"->")) or R.bin("==",v41,"<-")) or R.bin("==",v41,"..")) or R.bin("==",v41,"**")) or R.bin("==",v41,"<>")) or R.bin("==",v41,"::")) or R.bin("==",v41,"\\\\")) then
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("op",v41))
R.set(v24,R.num("1"),R.bin("+",v27,R.num("2")))
do return R["None"] end
end
local v42 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,v27)
if ((R.bin("==",v42,"(") or R.bin("==",v42,"[")) or R.bin("==",v42,"{")) then
R.set(v24,R.num("4"),R.bin("+",R.get(v24,R.num("4")),R.num("1")))
elseif ((R.bin("==",v42,")") or R.bin("==",v42,"]")) or R.bin("==",v42,"}")) then
R.set(v24,R.num("4"),R.bin("-",R.get(v24,R.num("4")),R.num("1")))
end
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("op",v42))
R.set(v24,R.num("1"),R.bin("+",v27,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for scan_one") end)
v1["scan_one"] = v23
local v43
v43 = R.fn("lex",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v44 = R.patternArg(A,K,0,"src")

do
local v45 = R.list(v44,R.num("1"),R.call(P["len"],v44),true,R.num("0"),R.list(),R.list(R.num("0")))
while R.bin("<=",R.get(v45,R.num("1")),R.get(v45,R.num("2"))) do
local v46 = R.call(v14,v45)
if (v46 and R.bin("<=",R.get(v45,R.num("1")),R.get(v45,R.num("2")))) then
R.call(v23,v45)
end
end
local v47 = R.get(v45,R.num("5"))
if (R.bin("==",R.call(P["len"],v47),R.num("0")) or R.bin("!=",R.get(R.get(v47,R.bin("-",R.call(P["len"],v47),R.num("1"))),R.num("0")),"nl")) then
R.call(P["push_back"],v47,R.list("nl","\n"))
end
local v48 = R.get(v45,R.num("6"))
while R.bin(">",R.call(P["len"],v48),R.num("1")) do
R.call(P["remove"],v48,R.bin("-",R.call(P["len"],v48),R.num("1")))
R.call(P["push_back"],v47,R.list("dedent",""))
end
R.call(P["push_back"],v47,R.list("eof",""))
do return v47 end

end
return R.None
end end
error("no matching clause for lex") end)
v1["lex"] = v43
local v49 = {__module=true}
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
local v63
local v64
local v65
local v66
local v67
local v68
local v69
local v70
local v71
local v72
local v73
local v74
local v75
local v76
local v77
local v78
local v79
local v80
local v81
local v82
local v83
local v84
local v85
local v86
local v87
local v88
local v89
local v90
v50 = R.fn("fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v91 = R.patternArg(A,K,0,"msg")

do
R.call(R["print"],R.bin("+","simpc: ",v91))
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for fail") end)
v49["fail"] = v50
v51 = R.fn("tk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v92 = R.patternArg(A,K,0,"ps")

do
local v93 = R.get(v92,R.num("0"))
local v94 = R.get(v92,R.num("1"))
if R.bin("<",v94,R.call(P["len"],v93)) then
do return R.get(v93,v94) end
end
do return R.list("eof","") end

end
return R.None
end end
error("no matching clause for tk") end)
v49["tk"] = v51
v52 = R.fn("tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v95 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v51,v95),R.num("1")) end

end
return R.None
end end
error("no matching clause for tt") end)
v49["tt"] = v52
v53 = R.fn("tk_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v96 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v51,v96),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk_kind") end)
v49["tk_kind"] = v53
v54 = R.fn("next_tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v97 = R.patternArg(A,K,0,"ps")

do
local v98 = R.get(v97,R.num("0"))
local v99 = R.bin("+",R.get(v97,R.num("1")),R.num("1"))
if R.bin("<",v99,R.call(P["len"],v98)) then
do return R.get(R.get(v98,v99),R.num("1")) end
end
do return "" end

end
return R.None
end end
error("no matching clause for next_tt") end)
v49["next_tt"] = v54
v55 = R.fn("tok_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","offset"},false,false) then
local v100 = R.patternArg(A,K,0,"ps")
local v101 = R.patternArg(A,K,1,"offset")

do
local v102 = R.get(v100,R.num("0"))
local v103 = R.bin("+",R.get(v100,R.num("1")),v101)
if R.bin("<",v103,R.call(P["len"],v102)) then
do return R.get(v102,v103) end
end
do return R.list("eof","") end

end
return R.None
end end
error("no matching clause for tok_at") end)
v49["tok_at"] = v55
v56 = R.fn("adv",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v104 = R.patternArg(A,K,0,"ps")

do
R.set(v104,R.num("1"),R.bin("+",R.get(v104,R.num("1")),R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for adv") end)
v49["adv"] = v56
v57 = R.fn("eat",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v105 = R.patternArg(A,K,0,"ps")
local v106 = R.patternArg(A,K,1,"text")

do
if R.bin("==",R.call(v52,v105),v106) then
R.call(v56,v105)
do return true end
end
do return false end

end
return R.None
end end
error("no matching clause for eat") end)
v49["eat"] = v57
v58 = R.fn("need",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v107 = R.patternArg(A,K,0,"ps")
local v108 = R.patternArg(A,K,1,"text")

do
if (not R.call(v57,v107,v108)) then
R.call(v50,R.bin("+",R.bin("+",R.bin("+","expected ",v108)," got "),R.call(v52,v107)))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for need") end)
v49["need"] = v58
v59 = R.fn("need_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v109 = R.patternArg(A,K,0,"ps")
local v110 = R.patternArg(A,K,1,"kind")

do
if R.bin("!=",R.call(v53,v109),v110) then
R.call(v50,R.bin("+",R.bin("+",R.bin("+","expected ",v110)," token got "),R.call(v53,v109)))
end
R.call(v56,v109)
do return R["None"] end

end
return R.None
end end
error("no matching clause for need_kind") end)
v49["need_kind"] = v59
v60 = R.fn("end_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v111 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v53,v111),"nl") then
R.call(v56,v111)
elseif (R.bin(">",R.call(P["len"],v111),R.num("2")) and R.get(v111,R.num("2"))) then
R.set(v111,R.num("2"),false)
else
R.call(v59,v111,"nl")
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for end_statement") end)
v49["end_statement"] = v60
v61 = R.fn("prec",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"oper"},false,false) then
local v112 = R.patternArg(A,K,0,"oper")

do
if (R.bin("==",v112,"or") or R.bin("==",v112,"||")) then
do return R.num("1") end
end
if (R.bin("==",v112,"and") or R.bin("==",v112,"&&")) then
do return R.num("2") end
end
if (((((R.bin("==",v112,"==") or R.bin("==",v112,"!=")) or R.bin("==",v112,"<")) or R.bin("==",v112,"<=")) or R.bin("==",v112,">")) or R.bin("==",v112,">=")) then
do return R.num("3") end
end
if (R.bin("==",v112,"+") or R.bin("==",v112,"-")) then
do return R.num("4") end
end
if ((R.bin("==",v112,"*") or R.bin("==",v112,"/")) or R.bin("==",v112,"%")) then
do return R.num("5") end
end
do return R.num("0") end

end
return R.None
end end
error("no matching clause for prec") end)
v49["prec"] = v61
v62 = R.fn("parse_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v113 = R.patternArg(A,K,0,"ps")

do
local v114 = R.list()
while R.bin("!=",R.call(v53,v113),"eof") do
if R.bin("==",R.call(v53,v113),"nl") then
R.call(v56,v113)
else
R.call(P["push_back"],v114,R.call(v79,v113))
end
end
do return v114 end

end
return R.None
end end
error("no matching clause for parse_program") end)
v49["parse_program"] = v62
v63 = R.fn("parse_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v115 = R.patternArg(A,K,0,"ps")

do
R.call(v59,v115,"nl")
R.call(v59,v115,"indent")
local v116 = R.list()
while (R.bin("!=",R.call(v53,v115),"dedent") and R.bin("!=",R.call(v53,v115),"eof")) do
if R.bin("==",R.call(v53,v115),"nl") then
R.call(v56,v115)
else
R.call(P["push_back"],v116,R.call(v79,v115))
end
end
R.call(v59,v115,"dedent")
do return v116 end

end
return R.None
end end
error("no matching clause for parse_block") end)
v49["parse_block"] = v63
v64 = R.fn("parse_if",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v117 = R.patternArg(A,K,0,"ps")

do
R.call(v56,v117)
local v118 = R.list()
local v119 = R.call(v80,v117)
R.call(v58,v117,":")
local v120 = R.call(v63,v117)
R.call(P["push_back"],v118,R.list(v119,v120))
while R.bin("==",R.call(v52,v117),"elif") do
R.call(v56,v117)
local v121 = R.call(v80,v117)
R.call(v58,v117,":")
local v122 = R.call(v63,v117)
R.call(P["push_back"],v118,R.list(v121,v122))
end
local v123 = R.list()
if R.bin("==",R.call(v52,v117),"else") then
R.call(v56,v117)
R.call(v58,v117,":")
v123 = R.assign(v123,R.call(v63,v117))
end
do return R.list("if",v118,v123) end

end
return R.None
end end
error("no matching clause for parse_if") end)
v49["parse_if"] = v64
v65 = R.fn("parse_while",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v124 = R.patternArg(A,K,0,"ps")

do
R.call(v56,v124)
local v125 = R.call(v80,v124)
R.call(v58,v124,":")
local v126 = R.call(v63,v124)
do return R.list("while",v125,v126) end

end
return R.None
end end
error("no matching clause for parse_while") end)
v49["parse_while"] = v65
v66 = R.fn("parse_pattern_multi",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v127 = R.patternArg(A,K,0,"ps")

do
local v128 = R.call(v69,v127)
if (not R.call(v57,v127,",")) then
do return v128 end
end
local v129 = R.list(v128)
while true do
R.call(P["push_back"],v129,R.call(v69,v127))
if (not R.call(v57,v127,",")) then
break
end
end
do return R.list("ptuple",v129) end

end
return R.None
end end
error("no matching clause for parse_pattern_multi") end)
v49["parse_pattern_multi"] = v66
v67 = R.fn("parse_for",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v130 = R.patternArg(A,K,0,"ps")
local v131 = R.patternArg(A,K,1,"kind")

do
R.call(v56,v130)
local v132 = R.call(v66,v130)
R.call(v58,v130,"in")
local v133 = R.call(v80,v130)
R.call(v58,v130,":")
local v134 = R.call(v63,v130)
if R.bin("==",v131,"efor") then
do return R.list("for",v132,v133,v134,true) end
end
do return R.list("for",v132,v133,v134,false) end

end
return R.None
end end
error("no matching clause for parse_for") end)
v49["parse_for"] = v67
v68 = R.fn("parse_map_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","typ"},false,false) then
local v135 = R.patternArg(A,K,0,"ps")
local v136 = R.patternArg(A,K,1,"typ")

do
local v137 = R.list()
local v138 = R.list()
if (not R.call(v57,v135,"}")) then
while true do
local v139 = R.call(v51,v135)
local v140 = R.get(v139,R.num("0"))
local v141 = R.get(v139,R.num("1"))
if R.bin("==",v140,"atom") then
R.call(v56,v135)
local v142 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v141,R.num("2"),R.call(P["len"],v141))
R.call(P["push_back"],v137,R.list("atom",v142))
if R.call(v57,v135,":") then
R.call(P["push_back"],v138,R.call(v69,v135))
else
R.call(P["push_back"],v138,R.list("pvar",v142))
end
elseif R.bin("==",v140,"str") then
R.call(v56,v135)
R.call(P["push_back"],v137,R.list("str",v141))
R.call(v58,v135,":")
R.call(P["push_back"],v138,R.call(v69,v135))
elseif R.bin("==",v141,"[") then
R.call(v56,v135)
local v143 = R.call(v80,v135)
R.call(v58,v135,"]")
R.call(v58,v135,":")
R.call(P["push_back"],v137,v143)
R.call(P["push_back"],v138,R.call(v69,v135))
elseif R.bin("==",v140,"name") then
R.call(v56,v135)
R.call(P["push_back"],v137,R.list("atom",v141))
if R.call(v57,v135,":") then
R.call(P["push_back"],v138,R.call(v69,v135))
else
R.call(P["push_back"],v138,R.list("pvar",v141))
end
else
R.call(v50,R.bin("+","bad map pattern key ",v141))
break
end
if (not R.call(v57,v135,",")) then
R.call(v58,v135,"}")
break
end
end
end
do return R.list("pmap",v136,v137,v138) end

end
return R.None
end end
error("no matching clause for parse_map_pattern") end)
v49["parse_map_pattern"] = v68
v69 = R.fn("parse_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v144 = R.patternArg(A,K,0,"ps")

do
local v145 = R.call(v51,v144)
local v146 = R.get(v145,R.num("0"))
local v147 = R.get(v145,R.num("1"))
if R.bin("==",v147,"{") then
R.call(v56,v144)
do return R.call(v68,v144,"") end
end
if ((R.bin("==",v146,"name") and R.bin("==",R.call(v54,v144),"%")) and R.bin("==",R.get(R.call(v55,v144,R.num("2")),R.num("1")),"{")) then
R.call(v56,v144)
R.call(v56,v144)
R.call(v56,v144)
do return R.call(v68,v144,v147) end
end
if R.bin("==",v147,"_") then
R.call(v56,v144)
do return R.list("pwild") end
end
if R.bin("==",v146,"num") then
R.call(v56,v144)
do return R.list("plit",R.list("num",v147)) end
end
if R.bin("==",v147,"^") then
R.call(v56,v144)
local v148 = R.call(v52,v144)
R.call(v56,v144)
do return R.list("plit",R.list("var",v148)) end
end
if R.bin("==",v147,"$") then
R.call(v56,v144)
local v149 = R.call(v52,v144)
R.call(v56,v144)
do return R.list("plit",R.list("var",v149)) end
end
if ((R.bin("==",v146,"name") and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v147,R.num("1"),R.num("1")),"$")) and R.bin(">",R.call(P["len"],v147),R.num("1"))) then
R.call(v56,v144)
do return R.list("plit",R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v147,R.num("2"),R.call(P["len"],v147)))) end
end
if R.bin("==",v146,"str") then
R.call(v56,v144)
if ((R.bin("==",R.call(v52,v144),"<>") or R.bin("==",R.call(v52,v144),"+")) or R.bin("==",R.call(v52,v144),"..")) then
R.call(v56,v144)
do return R.list("pprefix",R.list("str",v147),R.call(v69,v144)) end
end
do return R.list("plit",R.list("str",v147)) end
end
if R.bin("==",v146,"atom") then
R.call(v56,v144)
local v150 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v147,R.num("2"),R.call(P["len"],v147))
do return R.list("plit",R.list("atom",v150)) end
end
if (R.bin("==",v147,"true") or R.bin("==",v147,"false")) then
R.call(v56,v144)
do return R.list("plit",R.list("bool",v147)) end
end
if R.bin("==",v147,"None") then
R.call(v56,v144)
do return R.list("plit",R.list("none")) end
end
if R.bin("==",v147,"[") then
R.call(v56,v144)
local v151 = R.list()
local v152 = R.list()
if (not R.call(v57,v144,"]")) then
while true do
R.call(P["push_back"],v151,R.call(v69,v144))
if R.call(v57,v144,"|") then
v152 = R.assign(v152,R.list(R.call(v69,v144)))
R.call(v58,v144,"]")
break
end
if (not R.call(v57,v144,",")) then
R.call(v58,v144,"]")
break
end
end
end
do return R.list("plist",v151,v152) end
end
if R.bin("==",v147,"(") then
R.call(v56,v144)
local v153 = R.list()
if (not R.call(v57,v144,")")) then
while true do
R.call(P["push_back"],v153,R.call(v69,v144))
if (not R.call(v57,v144,",")) then
R.call(v58,v144,")")
break
end
end
end
do return R.list("ptuple",v153) end
end
if R.bin("==",v146,"name") then
R.call(v56,v144)
if R.bin("==",R.call(v52,v144),"(") then
R.call(v56,v144)
local v154 = R.list()
if (not R.call(v57,v144,")")) then
while true do
R.call(P["push_back"],v154,R.call(v69,v144))
if (not R.call(v57,v144,",")) then
R.call(v58,v144,")")
break
end
end
end
do return R.list("ptag",v147,v154) end
end
do return R.list("pvar",v147) end
end
R.call(v50,R.bin("+","bad pattern token ",v147))
do return R.list("pwild") end

end
return R.None
end end
error("no matching clause for parse_pattern") end)
v49["parse_pattern"] = v69
v70 = R.fn("read_annotation",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","mode"},false,false) then
local v155 = R.patternArg(A,K,0,"ps")
local v156 = R.patternArg(A,K,1,"mode")

do
local v157 = R.list()
local v158 = R.num("0")
while true do
local v159 = R.call(v51,v155)
local v160 = R.get(v159,R.num("0"))
local v161 = R.get(v159,R.num("1"))
if (((R.bin("==",v160,"eof") or R.bin("==",v160,"nl")) or R.bin("==",v160,"indent")) or R.bin("==",v160,"dedent")) then
break
end
if R.bin("==",v158,R.num("0")) then
if (R.bin("==",v156,"param") and ((R.bin("==",v161,",") or R.bin("==",v161,")")) or R.bin("==",v161,"\\\\"))) then
break
end
if (R.bin("==",v156,"closure_param") and ((R.bin("==",v161,",") or R.bin("==",v161,"|")) or R.bin("==",v161,")"))) then
break
end
if (R.bin("==",v156,"return") and (R.bin("==",v161,"=") or R.bin("==",v161,"when"))) then
break
end
if (R.bin("==",v156,"decl") and (R.bin("==",v161,"=") or R.bin("==",v161,":="))) then
break
end
end
if ((R.bin("==",v161,"(") or R.bin("==",v161,"[")) or R.bin("==",v161,"{")) then
v158 = R.assign(v158,R.bin("+",v158,R.num("1")))
elseif ((R.bin("==",v161,")") or R.bin("==",v161,"]")) or R.bin("==",v161,"}")) then
v158 = R.assign(v158,R.bin("-",v158,R.num("1")))
end
R.call(P["push_back"],v157,v161)
R.call(v56,v155)
end
do return v157 end

end
return R.None
end end
error("no matching clause for read_annotation") end)
v49["read_annotation"] = v70
v71 = R.fn("parse_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","closing"},false,false) then
local v162 = R.patternArg(A,K,0,"ps")
local v163 = R.patternArg(A,K,1,"closing")

do
R.call(v58,v162,"(")
local v164 = R.list()
local v165 = R.list()
local v166 = R.num("0")
if (not R.call(v57,v162,")")) then
while true do
R.call(P["push_back"],v164,R.call(v69,v162))
R.call(P["push_back"],v165,R.list())
if R.call(v57,v162,":") then
local v167 = R.call(v70,v162,"param")
local v168 = v166
while R.bin("<",v168,R.call(P["len"],v164)) do
R.set(v164,v168,R.list("pann",R.get(v164,v168),v167))
v168 = R.assign(v168,R.bin("+",v168,R.num("1")))
end
v166 = R.assign(v166,R.call(P["len"],v164))
end
if R.call(v57,v162,"\\\\") then
R.set(v165,R.bin("-",R.call(P["len"],v165),R.num("1")),R.list(R.call(v80,v162)))
end
if (not R.call(v57,v162,",")) then
R.call(v58,v162,v163)
break
end
end
end
do return R.list(v164,v165) end

end
return R.None
end end
error("no matching clause for parse_params") end)
v49["parse_params"] = v71
v72 = R.fn("parse_clause_generics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v169 = R.patternArg(A,K,0,"ps")

do
local v170 = R.list()
while R.bin("==",R.call(v52,v169),"'") do
R.call(v56,v169)
local v171 = R.call(v52,v169)
R.call(v56,v169)
R.call(P["push_back"],v170,R.bin("+","'",v171))
end
do return v170 end

end
return R.None
end end
error("no matching clause for parse_clause_generics") end)
v49["parse_clause_generics"] = v72
v73 = R.fn("parse_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v172 = R.patternArg(A,K,0,"ps")

do
R.call(v56,v172)
local v173 = R.call(v52,v172)
R.call(v56,v172)
local v174 = R.list()
while true do
local v175 = R.call(v72,v172)
if R.bin("!=",R.call(v52,v172),"(") then
R.call(v50,"expected function parameters")
break
end
local v176 = R.call(v71,v172,")")
local v177 = R.get(v176,R.num("0"))
local v178 = R.get(v176,R.num("1"))
local v179 = R.list()
if R.call(v57,v172,":") then
v179 = R.assign(v179,R.call(v70,v172,"return"))
end
local v180 = R.list()
if R.call(v57,v172,"when") then
v180 = R.assign(v180,R.list(R.call(v80,v172)))
end
R.call(v58,v172,"=")
local v181 = R.call(v63,v172)
R.call(P["push_back"],v174,R.list(v177,v178,v180,v181,v179,v175))
if (R.bin("==",R.call(v52,v172),"fun") and R.bin("==",R.call(v54,v172),v173)) then
R.call(v56,v172)
R.call(v56,v172)
else
break
end
end
do return R.list("fun",v173,v174) end

end
return R.None
end end
error("no matching clause for parse_function") end)
v49["parse_function"] = v73
v74 = R.fn("parse_typedef",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v182 = R.patternArg(A,K,0,"ps")

do
R.call(v56,v182)
local v183 = R.call(v52,v182)
R.call(v56,v182)
local v184 = R.list()
while R.bin("==",R.call(v52,v182),"'") do
R.call(v56,v182)
R.call(P["push_back"],v184,R.bin("+","'",R.call(v52,v182)))
R.call(v56,v182)
end
R.call(v58,v182,"=")
local v185 = R.call(v70,v182,"typedef")
R.call(v60,v182)
do return R.list("typedef",v183,v184,v185) end

end
return R.None
end end
error("no matching clause for parse_typedef") end)
v49["parse_typedef"] = v74
v75 = R.fn("parse_use",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v186 = R.patternArg(A,K,0,"ps")

do
R.call(v56,v186)
local v187 = R.list(R.list("name",R.call(v52,v186)))
R.call(v56,v186)
while true do
if R.bin("==",R.call(v52,v186),"...") then
R.call(v56,v186)
R.call(P["push_back"],v187,R.list("all"))
break
end
if (not R.call(v57,v186,".")) then
break
end
if R.bin("==",R.call(v52,v186),"...") then
R.call(v56,v186)
R.call(P["push_back"],v187,R.list("all"))
break
end
if R.call(v57,v186,"{") then
local v188 = R.list()
if (not R.call(v57,v186,"}")) then
while true do
R.call(P["push_back"],v188,R.call(v52,v186))
R.call(v56,v186)
if (not R.call(v57,v186,",")) then
R.call(v58,v186,"}")
break
end
end
end
R.call(P["push_back"],v187,R.list("group",v188))
break
end
R.call(P["push_back"],v187,R.list("name",R.call(v52,v186)))
R.call(v56,v186)
end
R.call(v60,v186)
do return R.list("use",v187) end

end
return R.None
end end
error("no matching clause for parse_use") end)
v49["parse_use"] = v75
v76 = R.fn("parse_mod",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v189 = R.patternArg(A,K,0,"ps")

do
R.call(v56,v189)
local v190 = R.call(v52,v189)
R.call(v56,v189)
R.call(v58,v189,":")
local v191 = R.call(v63,v189)
do return R.list("mod",v190,v191) end

end
return R.None
end end
error("no matching clause for parse_mod") end)
v49["parse_mod"] = v76
v77 = R.fn("label_active",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","name"},false,false) then
local v192 = R.patternArg(A,K,0,"ps")
local v193 = R.patternArg(A,K,1,"name")

do
if R.bin("<",R.call(P["len"],v192),R.num("4")) then
do return false end
end
for v194 in R.iter(R.get(v192,R.num("3"))) do
if true then
local v195 = v194

if R.bin("==",v195,v193) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_active") end)
v49["label_active"] = v77
v78 = R.fn("scan_top_assign",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","want"},false,false) then
local v196 = R.patternArg(A,K,0,"ps")
local v197 = R.patternArg(A,K,1,"want")

do
local v198 = R.get(v196,R.num("0"))
local v199 = R.get(v196,R.num("1"))
local v200 = R.num("0")
while R.bin("<",v199,R.call(P["len"],v198)) do
local v201 = R.get(v198,v199)
local v202 = R.get(v201,R.num("0"))
local v203 = R.get(v201,R.num("1"))
if (((R.bin("==",v202,"nl") or R.bin("==",v202,"eof")) or R.bin("==",v202,"indent")) or R.bin("==",v202,"dedent")) then
do return false end
end
if (R.bin("==",v200,R.num("0")) and R.bin("==",v203,v197)) then
do return true end
end
if ((R.bin("==",v203,"(") or R.bin("==",v203,"[")) or R.bin("==",v203,"{")) then
v200 = R.assign(v200,R.bin("+",v200,R.num("1")))
elseif ((R.bin("==",v203,")") or R.bin("==",v203,"]")) or R.bin("==",v203,"}")) then
v200 = R.assign(v200,R.bin("-",v200,R.num("1")))
end
v199 = R.assign(v199,R.bin("+",v199,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_top_assign") end)
v49["scan_top_assign"] = v78
v79 = R.fn("parse_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v204 = R.patternArg(A,K,0,"ps")

do
local v205 = R.call(v51,v204)
local v206 = R.get(v205,R.num("1"))
if R.bin("==",v206,"use") then
do return R.call(v75,v204) end
end
if R.bin("==",v206,"typedef") then
do return R.call(v74,v204) end
end
if R.bin("==",v206,"mod") then
do return R.call(v76,v204) end
end
if R.bin("==",v206,"fun") then
do return R.call(v73,v204) end
end
if (((R.bin("==",R.get(v205,R.num("0")),"name") or R.bin("==",v206,"block")) and R.bin("==",R.call(v54,v204),":")) and R.bin("==",R.get(R.call(v55,v204,R.num("2")),R.num("0")),"nl")) then
local v207 = v206
R.call(v56,v204)
R.call(v56,v204)
if R.bin("<",R.call(P["len"],v204),R.num("4")) then
R.call(P["push_back"],v204,R.list())
end
R.call(P["push_back"],R.get(v204,R.num("3")),v207)
local v208 = R.call(v63,v204)
R.call(P["remove"],R.get(v204,R.num("3")),R.bin("-",R.call(P["len"],R.get(v204,R.num("3"))),R.num("1")))
do return R.list("labeled",v207,v208) end
end
if R.bin("==",v206,"if") then
do return R.call(v64,v204) end
end
if R.bin("==",v206,"while") then
do return R.call(v65,v204) end
end
if (R.bin("==",v206,"for") or R.bin("==",v206,"efor")) then
do return R.call(v67,v204,v206) end
end
if R.bin("==",v206,"return") then
R.call(v56,v204)
if R.bin("==",R.call(v53,v204),"nl") then
R.call(v59,v204,"nl")
do return R.list("return",R.list("none")) end
end
local v209 = R.call(v80,v204)
R.call(v60,v204)
do return R.list("return",v209) end
end
if R.bin("==",v206,"break") then
R.call(v56,v204)
if R.bin("==",R.call(v53,v204),"nl") then
R.call(v59,v204,"nl")
do return R.list("break") end
end
local v210 = R.call(v51,v204)
if ((R.bin("==",R.get(v210,R.num("0")),"name") and R.bin("==",R.get(R.call(v55,v204,R.num("1")),R.num("0")),"nl")) and R.call(v77,v204,R.get(v210,R.num("1")))) then
R.call(v56,v204)
R.call(v60,v204)
do return R.list("break_label",R.get(v210,R.num("1"))) end
end
local v211 = R.call(v80,v204)
R.call(v60,v204)
do return R.list("break_value",v211) end
end
if (R.bin("==",R.get(v205,R.num("0")),"name") and R.bin("==",R.call(v54,v204),":=")) then
R.call(v56,v204)
R.call(v56,v204)
local v212 = R.call(v80,v204)
R.call(v60,v204)
do return R.list("decl",v206,v212) end
end
if (R.bin("==",R.get(v205,R.num("0")),"name") and R.bin("==",R.call(v54,v204),":")) then
R.call(v56,v204)
R.call(v56,v204)
local v213 = R.call(v70,v204,"decl")
if R.bin("==",R.call(P["len"],v213),R.num("0")) then
R.call(v50,"empty type annotation")
end
if ((not R.call(v57,v204,"=")) and (not R.call(v57,v204,":="))) then
R.call(v50,"expected = after type annotation")
end
local v214 = R.call(v80,v204)
if ((R.bin(">",R.call(P["len"],v213),R.num("0")) and R.bin("==",R.get(v214,R.num("0")),"maplit")) and R.bin("==",R.get(v214,R.num("1")),"")) then
R.set(v214,R.num("1"),R.get(v213,R.num("0")))
end
R.call(v60,v204)
do return R.list("decl_typed",v206,v213,v214) end
end
if R.call(v78,v204,":=") then
local v215 = R.call(v66,v204)
R.call(v58,v204,":=")
local v216 = R.call(v80,v204)
R.call(v60,v204)
do return R.list("destructure",v215,v216) end
end
local v217 = R.call(v80,v204)
if R.bin("==",R.call(v52,v204),"=") then
R.call(v56,v204)
local v218 = R.call(v80,v204)
R.call(v60,v204)
do return R.list("assign",v217,v218) end
end
R.call(v60,v204)
do return R.list("expr",v217) end

end
return R.None
end end
error("no matching clause for parse_statement") end)
v49["parse_statement"] = v79
v80 = R.fn("parse_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v219 = R.patternArg(A,K,0,"ps")

do
do return R.call(v81,v219,R.num("1")) end

end
return R.None
end end
error("no matching clause for parse_expr") end)
v49["parse_expr"] = v80
v81 = R.fn("parse_binary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","minp"},false,false) then
local v220 = R.patternArg(A,K,0,"ps")
local v221 = R.patternArg(A,K,1,"minp")

do
local v222 = R.call(v82,v220)
while true do
local v223 = R.call(v52,v220)
local v224 = R.call(v61,v223)
if (R.bin("==",v224,R.num("0")) or R.bin("<",v224,v221)) then
break
end
R.call(v56,v220)
local v225 = R.call(v81,v220,R.bin("+",v224,R.num("1")))
v222 = R.assign(v222,R.list("binary",v223,v222,v225))
end
do return v222 end

end
return R.None
end end
error("no matching clause for parse_binary") end)
v49["parse_binary"] = v81
v82 = R.fn("parse_unary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v226 = R.patternArg(A,K,0,"ps")

do
local v227 = R.call(v52,v226)
if ((R.bin("==",v227,"-") or R.bin("==",v227,"not")) or R.bin("==",v227,"!")) then
R.call(v56,v226)
do return R.list("unary",v227,R.call(v82,v226)) end
end
do return R.call(v83,v226) end

end
return R.None
end end
error("no matching clause for parse_unary") end)
v49["parse_unary"] = v82
v83 = R.fn("parse_postfix",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v228 = R.patternArg(A,K,0,"ps")

do
local v229 = R.call(v90,v228)
while true do
if R.bin("==",R.call(v52,v228),"(") then
R.call(v56,v228)
local v230 = R.list()
if (not R.call(v57,v228,")")) then
while true do
R.call(P["push_back"],v230,R.call(v80,v228))
if R.call(v57,v228,",") then
if R.call(v57,v228,")") then
break
end
else
R.call(v58,v228,")")
break
end
end
end
v229 = R.assign(v229,R.list("call",v229,v230))
elseif R.bin("==",R.call(v52,v228),".") then
R.call(v56,v228)
local v231 = R.call(v52,v228)
R.call(v56,v228)
v229 = R.assign(v229,R.list("field",v229,v231))
elseif R.bin("==",R.call(v52,v228),"[") then
R.call(v56,v228)
local v232 = R.call(v80,v228)
R.call(v58,v228,"]")
v229 = R.assign(v229,R.list("index",v229,v232))
elseif R.bin("==",R.call(v52,v228),"?") then
R.call(v56,v228)
v229 = R.assign(v229,R.list("propagate",v229))
else
break
end
end
do return v229 end

end
return R.None
end end
error("no matching clause for parse_postfix") end)
v49["parse_postfix"] = v83
v84 = R.fn("parse_map_entries",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","map_keys","vals"},false,false) then
local v233 = R.patternArg(A,K,0,"ps")
local v234 = R.patternArg(A,K,1,"map_keys")
local v235 = R.patternArg(A,K,2,"vals")

do
while (not R.call(v57,v233,"}")) do
local v236 = R.call(v51,v233)
local v237 = R.get(v236,R.num("0"))
local v238 = R.get(v236,R.num("1"))
if R.bin("==",v237,"atom") then
R.call(v56,v233)
local v239 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v238,R.num("2"),R.call(P["len"],v238))
R.call(P["push_back"],v234,R.list("atom",v239))
if R.call(v57,v233,":") then
R.call(P["push_back"],v235,R.call(v80,v233))
else
R.call(P["push_back"],v235,R.list("var",v239))
end
elseif R.bin("==",v237,"str") then
R.call(v56,v233)
R.call(P["push_back"],v234,R.list("str",v238))
R.call(v58,v233,":")
R.call(P["push_back"],v235,R.call(v80,v233))
elseif R.bin("==",v238,"[") then
R.call(v56,v233)
local v240 = R.call(v80,v233)
R.call(v58,v233,"]")
R.call(v58,v233,":")
R.call(P["push_back"],v234,v240)
R.call(P["push_back"],v235,R.call(v80,v233))
elseif R.bin("==",v237,"name") then
R.call(v56,v233)
R.call(P["push_back"],v234,R.list("atom",v238))
R.call(v58,v233,":")
R.call(P["push_back"],v235,R.call(v80,v233))
else
R.call(v50,R.bin("+","bad map key ",v238))
break
end
if (not R.call(v57,v233,",")) then
R.call(v58,v233,"}")
break
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_map_entries") end)
v49["parse_map_entries"] = v84
v85 = R.fn("parse_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v241 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v53,v241),"nl") then
do return R.list(R.call(v63,v241),true) end
end
local v242 = R.call(v80,v241)
do return R.list(R.list(R.list("expr",v242)),false) end

end
return R.None
end end
error("no matching clause for parse_branch_body") end)
v49["parse_branch_body"] = v85
v86 = R.fn("parse_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v243 = R.patternArg(A,K,0,"ps")

do
R.call(v56,v243)
local v244 = R.list()
local v245 = R.call(v80,v243)
R.call(v58,v243,":")
local v246 = R.call(v85,v243)
R.call(P["push_back"],v244,R.list(v245,R.get(v246,R.num("0"))))
local v247 = R.get(v246,R.num("1"))
while R.bin("==",R.call(v52,v243),"elif") do
R.call(v56,v243)
local v248 = R.call(v80,v243)
R.call(v58,v243,":")
local v249 = R.call(v85,v243)
R.call(P["push_back"],v244,R.list(v248,R.get(v249,R.num("0"))))
v247 = R.assign(v247,R.get(v249,R.num("1")))
end
local v250 = R.list()
if R.bin("==",R.call(v52,v243),"else") then
R.call(v56,v243)
R.call(v58,v243,":")
local v251 = R.call(v85,v243)
v250 = R.assign(v250,R.get(v251,R.num("0")))
v247 = R.assign(v247,R.get(v251,R.num("1")))
end
if v247 then
R.set(v243,R.num("2"),true)
end
do return R.list("ifexpr",v244,v250) end

end
return R.None
end end
error("no matching clause for parse_if_expr") end)
v49["parse_if_expr"] = v86
v87 = R.fn("parse_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v252 = R.patternArg(A,K,0,"ps")

do
R.call(v56,v252)
local v253 = R.list(R.call(v80,v252))
while R.call(v57,v252,",") do
R.call(P["push_back"],v253,R.call(v80,v252))
end
R.call(v58,v252,":")
R.call(v59,v252,"nl")
R.call(v59,v252,"indent")
local v254 = R.list()
while (R.bin("!=",R.call(v53,v252),"dedent") and R.bin("!=",R.call(v53,v252),"eof")) do
if R.bin("==",R.call(v53,v252),"nl") then
R.call(v56,v252)
else
local v255 = R.call(v66,v252)
local v256 = R.list()
if R.call(v57,v252,"when") then
v256 = R.assign(v256,R.list(R.call(v80,v252)))
end
R.call(v58,v252,"=>")
local v257 = R.list()
if R.bin("==",R.call(v53,v252),"nl") then
v257 = R.assign(v257,R.call(v63,v252))
elseif (R.bin("==",R.call(v52,v252),"_") and R.bin("==",R.call(v54,v252),"")) then
R.call(v56,v252)
R.call(v59,v252,"nl")
else
local v258 = R.call(v80,v252)
v257 = R.assign(v257,R.list(R.list("expr",v258)))
R.call(v60,v252)
end
R.call(P["push_back"],v254,R.list(v255,v256,v257))
end
end
R.call(v59,v252,"dedent")
R.set(v252,R.num("2"),true)
do return R.list("matchexpr",v253,v254) end

end
return R.None
end end
error("no matching clause for parse_match_expr") end)
v49["parse_match_expr"] = v87
v88 = R.fn("parse_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v259 = R.patternArg(A,K,0,"ps")
local v260 = R.patternArg(A,K,1,"kind")

do
R.call(v56,v259)
if R.bin("==",v260,"while") then
local v261 = R.call(v80,v259)
R.call(v58,v259,":")
local v262 = R.call(v63,v259)
R.set(v259,R.num("2"),true)
do return R.list("loopexpr","while",v261,R.list(),R.list(),v262) end
end
if (R.bin("==",v260,"for") or R.bin("==",v260,"efor")) then
local v263 = R.call(v66,v259)
R.call(v58,v259,"in")
local v264 = R.call(v80,v259)
R.call(v58,v259,":")
local v265 = R.call(v63,v259)
R.set(v259,R.num("2"),true)
do return R.list("loopexpr",v260,R.list("none"),v263,v264,v265) end
end
R.call(v58,v259,":")
local v266 = R.call(v63,v259)
R.set(v259,R.num("2"),true)
do return R.list("loopexpr","loop",R.list("none"),R.list(),R.list(),v266) end

end
return R.None
end end
error("no matching clause for parse_loop_expr") end)
v49["parse_loop_expr"] = v88
v89 = R.fn("parse_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v267 = R.patternArg(A,K,0,"ps")

do
local v268 = R.list()
if R.call(v57,v267,"}") then
do return v268 end
end
while true do
local v269 = R.call(v51,v267)
local v270 = R.get(v269,R.num("1"))
if R.bin("==",v270,"return") then
R.call(v56,v267)
if (R.bin("==",R.call(v52,v267),"}") or R.bin("==",R.call(v52,v267),";")) then
R.call(P["push_back"],v268,R.list("return",R.list("none")))
else
R.call(P["push_back"],v268,R.list("return",R.call(v80,v267)))
end
elseif R.bin("==",v270,"break") then
R.call(v56,v267)
if (R.bin("==",R.call(v52,v267),"}") or R.bin("==",R.call(v52,v267),";")) then
R.call(P["push_back"],v268,R.list("break"))
else
R.call(P["push_back"],v268,R.list("break_value",R.call(v80,v267)))
end
elseif (R.bin("==",R.get(v269,R.num("0")),"name") and R.bin("==",R.call(v54,v267),":=")) then
R.call(v56,v267)
R.call(v56,v267)
R.call(P["push_back"],v268,R.list("decl",v270,R.call(v80,v267)))
else
local v271 = R.call(v80,v267)
if R.bin("==",R.call(v52,v267),"=") then
R.call(v56,v267)
R.call(P["push_back"],v268,R.list("assign",v271,R.call(v80,v267)))
else
R.call(P["push_back"],v268,R.list("expr",v271))
end
end
if R.call(v57,v267,"}") then
break
end
R.call(v58,v267,";")
if R.call(v57,v267,"}") then
break
end
end
do return v268 end

end
return R.None
end end
error("no matching clause for parse_closure_body") end)
v49["parse_closure_body"] = v89
v90 = R.fn("parse_primary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v272 = R.patternArg(A,K,0,"ps")

do
local v273 = R.call(v51,v272)
local v274 = R.get(v273,R.num("0"))
local v275 = R.get(v273,R.num("1"))
if R.bin("==",v275,"if") then
do return R.call(v86,v272) end
end
if R.bin("==",v275,"match") then
do return R.call(v87,v272) end
end
if (((R.bin("==",v275,"loop") or R.bin("==",v275,"while")) or R.bin("==",v275,"for")) or R.bin("==",v275,"efor")) then
do return R.call(v88,v272,v275) end
end
if R.bin("==",v275,"{") then
R.call(v56,v272)
local v276 = R.list()
local v277 = R.list()
R.call(v84,v272,v276,v277)
do return R.list("maplit","",v276,v277) end
end
if ((R.bin("==",v274,"name") and R.bin("==",R.call(v54,v272),"%")) and R.bin("==",R.get(R.call(v55,v272,R.num("2")),R.num("1")),"{")) then
R.call(v56,v272)
R.call(v56,v272)
R.call(v56,v272)
local v278 = R.list()
local v279 = R.list()
R.call(v84,v272,v278,v279)
do return R.list("maplit",v275,v278,v279) end
end
if R.bin("==",v275,"(") then
R.call(v56,v272)
if R.call(v57,v272,")") then
do return R.list("tuple",R.list()) end
end
local v280 = R.call(v80,v272)
if R.call(v57,v272,")") then
do return v280 end
end
R.call(v58,v272,",")
local v281 = R.list(v280)
while true do
if R.call(v57,v272,")") then
break
end
R.call(P["push_back"],v281,R.call(v80,v272))
if R.call(v57,v272,",") then
if R.call(v57,v272,")") then
break
end
else
R.call(v58,v272,")")
break
end
end
do return R.list("tuple",v281) end
end
if R.bin("==",v275,"[") then
R.call(v56,v272)
local v282 = R.list()
if (not R.call(v57,v272,"]")) then
while true do
R.call(P["push_back"],v282,R.call(v80,v272))
if R.call(v57,v272,",") then
if R.call(v57,v272,"]") then
break
end
else
R.call(v58,v272,"]")
break
end
end
end
do return R.list("list",v282) end
end
if (R.bin("==",v275,"|") or R.bin("==",v275,"||")) then
R.call(v56,v272)
local v283 = R.list()
if (R.bin("==",v275,"|") and (not R.call(v57,v272,"|"))) then
while true do
R.call(P["push_back"],v283,R.call(v69,v272))
if R.call(v57,v272,":") then
while ((R.bin("!=",R.call(v52,v272),",") and R.bin("!=",R.call(v52,v272),"|")) and R.bin("!=",R.call(v52,v272),"")) do
R.call(v56,v272)
end
end
if (not R.call(v57,v272,",")) then
R.call(v58,v272,"|")
break
end
end
end
R.call(v58,v272,"{")
local v284 = R.call(v89,v272)
do return R.list("closure",v283,v284) end
end
R.call(v56,v272)
if R.bin("==",v274,"num") then
do return R.list("num",v275) end
end
if R.bin("==",v274,"str") then
do return R.list("str",v275) end
end
if (R.bin("==",v275,"true") or R.bin("==",v275,"false")) then
do return R.list("bool",v275) end
end
if R.bin("==",v275,"None") then
do return R.list("none") end
end
if R.bin("==",v274,"atom") then
local v285 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v275,R.num("2"),R.call(P["len"],v275))
do return R.list("atom",v285) end
end
if R.bin("==",v274,"name") then
do return R.list("var",v275) end
end
R.call(v50,R.bin("+","unexpected token ",v275))
do return R.list("none") end

end
return R.None
end end
error("no matching clause for parse_primary") end)
v49["parse_primary"] = v90
local v286 = {__module=true}
local v287
local v288
local v289
local v290
local v291
local v292
local v293
local v294
local v295
v287 = R.fn("module_loaded",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v296 = R.patternArg(A,K,0,"root")
local v297 = R.patternArg(A,K,1,"ctx")

do
for v298 in R.iter(R.get(v297,R.num("3"))) do
if true then
local v299 = v298

if R.bin("==",R.get(v299,R.num("0")),v296) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loaded") end)
v286["module_loaded"] = v287
v288 = R.fn("module_loading",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v300 = R.patternArg(A,K,0,"root")
local v301 = R.patternArg(A,K,1,"ctx")

do
for v302 in R.iter(R.get(v301,R.num("13"))) do
if true then
local v303 = v302

if R.bin("==",v303,v300) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loading") end)
v286["module_loading"] = v288
v289 = R.fn("read_module_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir"},false,false) then
local v304 = R.patternArg(A,K,0,"root")
local v305 = R.patternArg(A,K,1,"dir")

do
local v306 = R.call(P["read_file"],R.bin("+",R.bin("+",R.bin("+",v305,"/"),v304),".simp"))
if (not R.call(P["is_err"],v306)) then
do return R.call(P["unwrap"],v306) end
end
local v307 = R.call(P["read_file"],R.bin("+",R.bin("+",R.bin("+",v305,"/"),v304),"/mod.simp"))
if R.call(P["is_err"],v307) then
R.call(v49["fail"],R.bin("+",R.bin("+",R.bin("+","missing module ",v304),": "),R.call(R["str"],R.call(P["unwrap_err"],v307))))
end
do return R.call(P["unwrap"],v307) end

end
return R.None
end end
error("no matching clause for read_module_source") end)
v286["read_module_source"] = v289
v290 = R.fn("collect_inline_mods",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v308 = R.patternArg(A,K,0,"stmts")
local v309 = R.patternArg(A,K,1,"out")

do
for v310 in R.iter(v308) do
if true then
local v311 = v310

if R.bin("==",R.get(v311,R.num("0")),"mod") then
R.call(P["push_back"],v309,R.get(v311,R.num("1")))
R.call(v290,R.get(v311,R.num("2")),v309)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_inline_mods") end)
v286["collect_inline_mods"] = v290
v291 = R.fn("name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v312 = R.patternArg(A,K,0,"items")
local v313 = R.patternArg(A,K,1,"want")

do
for v314 in R.iter(v312) do
if true then
local v315 = v314

if R.bin("==",v315,v313) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for name_in_list") end)
v286["name_in_list"] = v291
v292 = R.fn("load_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir","ctx"},false,false) then
local v316 = R.patternArg(A,K,0,"root")
local v317 = R.patternArg(A,K,1,"dir")
local v318 = R.patternArg(A,K,2,"ctx")

do
if R.call(v287,v316,v318) then
do return R["None"] end
end
if R.call(v288,v316,v318) then
R.call(v49["fail"],R.bin("+","import cycle at module ",v316))
end
R.call(P["push_back"],R.get(v318,R.num("13")),v316)
local v319 = R.call(v289,v316,v317)
local v320 = R.call(v1["lex"],v319)
local v321 = R.list(v320,R.num("0"),false,R.list())
local v322 = R.call(v49["parse_program"],v321)
R.call(v295,v322,v317,v318)
R.call(P["remove"],R.get(v318,R.num("13")),R.bin("-",R.call(P["len"],R.get(v318,R.num("13"))),R.num("1")))
R.call(P["push_back"],R.get(v318,R.num("3")),R.list(v316,v322))
do return R["None"] end

end
return R.None
end end
error("no matching clause for load_module") end)
v286["load_module"] = v292
v293 = R.fn("package_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v323 = R.patternArg(A,K,0,"root")
local v324 = R.patternArg(A,K,1,"ctx")

do
if R.bin("<=",R.call(P["len"],v324),R.num("14")) then
do return false end
end
do return R.call(v291,R.get(v324,R.num("14")),v323) end

end
return R.None
end end
error("no matching clause for package_root") end)
v286["package_root"] = v293
v294 = R.fn("resolve_uses_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx","inline_names"},false,false) then
local v325 = R.patternArg(A,K,0,"stmts")
local v326 = R.patternArg(A,K,1,"dir")
local v327 = R.patternArg(A,K,2,"ctx")
local v328 = R.patternArg(A,K,3,"inline_names")

do
for v329 in R.iter(v325) do
if true then
local v330 = v329

if R.bin("==",R.get(v330,R.num("0")),"use") then
local v331 = R.get(v330,R.num("1"))
if R.bin(">",R.call(P["len"],v331),R.num("0")) then
local v332 = R.get(R.get(v331,R.num("0")),R.num("1"))
if ((R.bin("!=",v332,"FunTools") and (not R.call(v291,v328,v332))) and (not R.call(v293,v332,v327))) then
R.call(v292,v332,v326,v327)
end
end
elseif R.bin("==",R.get(v330,R.num("0")),"mod") then
R.call(v294,R.get(v330,R.num("2")),v326,v327,v328)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses_with") end)
v286["resolve_uses_with"] = v294
v295 = R.fn("resolve_uses",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx"},false,false) then
local v333 = R.patternArg(A,K,0,"stmts")
local v334 = R.patternArg(A,K,1,"dir")
local v335 = R.patternArg(A,K,2,"ctx")

do
local v336 = R.list()
R.call(v290,v333,v336)
R.call(v294,v333,v334,v335,v336)
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses") end)
v286["resolve_uses"] = v295
local v337 = {__module=true}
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
v338 = R.fn("in_type_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v357 = R.patternArg(A,K,0,"items")
local v358 = R.patternArg(A,K,1,"want")

do
for v359 in R.iter(v357) do
if true then
local v360 = v359

if R.bin("==",v360,v358) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_type_list") end)
v337["in_type_list"] = v338
v339 = R.fn("type_starts_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v361 = R.patternArg(A,K,0,"s")

do
do return (R.bin(">",R.call(P["len"],v361),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v361,R.num("1"),R.num("1")),"'")) end

end
return R.None
end end
error("no matching clause for type_starts_quote") end)
v337["type_starts_quote"] = v339
v340 = R.fn("type_text_slice",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","start","stop"},false,false) then
local v362 = R.patternArg(A,K,0,"items")
local v363 = R.patternArg(A,K,1,"start")
local v364 = R.patternArg(A,K,2,"stop")

do
local v365 = R.list()
local v366 = v363
while (R.bin("<",v366,v364) and R.bin("<",v366,R.call(P["len"],v362))) do
R.call(P["push_back"],v365,R.get(v362,v366))
v366 = R.assign(v366,R.bin("+",v366,R.num("1")))
end
do return v365 end

end
return R.None
end end
error("no matching clause for type_text_slice") end)
v337["type_text_slice"] = v340
v341 = R.fn("normalize_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens"},false,false) then
local v367 = R.patternArg(A,K,0,"tokens")

do
local v368 = R.list()
local v369 = R.num("0")
while R.bin("<",v369,R.call(P["len"],v367)) do
local v370 = R.get(v367,v369)
if ((R.bin("==",v370,"'") and R.bin("<",R.bin("+",v369,R.num("1")),R.call(P["len"],v367))) and R.bin("!=",R.get(v367,R.bin("+",v369,R.num("1"))),"(")) then
R.call(P["push_back"],v368,R.bin("+","'",R.get(v367,R.bin("+",v369,R.num("1")))))
v369 = R.assign(v369,R.bin("+",v369,R.num("2")))
else
R.call(P["push_back"],v368,v370)
v369 = R.assign(v369,R.bin("+",v369,R.num("1")))
end
end
do return v368 end

end
return R.None
end end
error("no matching clause for normalize_type_tokens") end)
v337["normalize_type_tokens"] = v341
v342 = R.fn("find_type_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"aliases","name"},false,false) then
local v371 = R.patternArg(A,K,0,"aliases")
local v372 = R.patternArg(A,K,1,"name")

do
for v373 in R.iter(v371) do
if true then
local v374 = v373

if R.bin("==",R.get(v374,R.num("0")),v372) then
do return v374 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for find_type_alias") end)
v337["find_type_alias"] = v342
v343 = R.fn("alias_param_index",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","tok"},false,false) then
local v375 = R.patternArg(A,K,0,"params")
local v376 = R.patternArg(A,K,1,"tok")

do
local v377 = R.num("0")
while R.bin("<",v377,R.call(P["len"],v375)) do
if R.bin("==",R.get(v375,v377),v376) then
do return v377 end
end
v377 = R.assign(v377,R.bin("+",v377,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for alias_param_index") end)
v337["alias_param_index"] = v343
v344 = R.fn("type_quote_arg",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v378 = R.patternArg(A,K,0,"body")

do
if R.bin("==",R.call(P["len"],v378),R.num("0")) then
do return R.list() end
end
local v379 = false
local v380 = R.num("0")
for v381 in R.iter(v378) do
if true then
local v382 = v381

if (R.bin("==",v382,"(") or R.bin("==",v382,"[")) then
v380 = R.assign(v380,R.bin("+",v380,R.num("1")))
elseif (R.bin("==",v382,")") or R.bin("==",v382,"]")) then
v380 = R.assign(v380,R.bin("-",v380,R.num("1")))
elseif (R.bin("==",v382,"|") and R.bin("==",v380,R.num("0"))) then
v379 = R.assign(v379,true)
end
end end
if (v379 or R.bin("==",R.get(v378,R.num("0")),"(")) then
local v383 = R.list("'","(")
for v384 in R.iter(v378) do
if true then
local v385 = v384

R.call(P["push_back"],v383,v385)
end end
R.call(P["push_back"],v383,")")
do return v383 end
end
if R.call(v339,R.get(v378,R.num("0"))) then
do return v378 end
end
local v386 = R.list(R.bin("+","'",R.get(v378,R.num("0"))))
local v387 = R.num("1")
while R.bin("<",v387,R.call(P["len"],v378)) do
R.call(P["push_back"],v386,R.get(v378,v387))
v387 = R.assign(v387,R.bin("+",v387,R.num("1")))
end
do return v386 end

end
return R.None
end end
error("no matching clause for type_quote_arg") end)
v337["type_quote_arg"] = v344
v345 = R.fn("type_group_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","open_at"},false,false) then
local v388 = R.patternArg(A,K,0,"tokens")
local v389 = R.patternArg(A,K,1,"open_at")

do
local v390 = R.num("0")
local v391 = v389
while R.bin("<",v391,R.call(P["len"],v388)) do
if R.bin("==",R.get(v388,v391),"(") then
v390 = R.assign(v390,R.bin("+",v390,R.num("1")))
elseif R.bin("==",R.get(v388,v391),")") then
v390 = R.assign(v390,R.bin("-",v390,R.num("1")))
if R.bin("==",v390,R.num("0")) then
do return v391 end
end
end
v391 = R.assign(v391,R.bin("+",v391,R.num("1")))
end
do return R.bin("-",R.call(P["len"],v388),R.num("1")) end

end
return R.None
end end
error("no matching clause for type_group_end") end)
v337["type_group_end"] = v345
v346 = R.fn("expand_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars","depth"},false,false) then
local v392 = R.patternArg(A,K,0,"tokens")
local v393 = R.patternArg(A,K,1,"aliases")
local v394 = R.patternArg(A,K,2,"vars")
local v395 = R.patternArg(A,K,3,"depth")

do
if (R.bin(">",v395,R.num("32")) or R.bin("==",R.call(P["len"],v393),R.num("0"))) then
do return v392 end
end
local v396 = R.list()
local v397 = R.num("0")
while R.bin("<",v397,R.call(P["len"],v392)) do
local v398 = R.get(v392,v397)
if ((R.bin("==",v398,"'") and R.bin("<",R.bin("+",v397,R.num("1")),R.call(P["len"],v392))) and R.bin("==",R.get(v392,R.bin("+",v397,R.num("1"))),"(")) then
local v399 = R.call(v345,v392,R.bin("+",v397,R.num("1")))
local v400 = R.call(v340,v392,R.bin("+",v397,R.num("2")),v399)
R.call(P["push_back"],v396,"'")
R.call(P["push_back"],v396,"(")
for v401 in R.iter(R.call(v346,v400,v393,v394,R.bin("+",v395,R.num("1")))) do
if true then
local v402 = v401

R.call(P["push_back"],v396,v402)
end end
R.call(P["push_back"],v396,")")
v397 = R.assign(v397,R.bin("+",v399,R.num("1")))
elseif (R.call(v339,v398) and R.bin(">",R.call(P["len"],v398),R.num("1"))) then
local v403 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v398,R.num("2"),R.call(P["len"],v398))
local v404 = R.list()
if (not R.call(v338,v394,v403)) then
v404 = R.assign(v404,R.call(v342,v393,v403))
end
if (R.bin(">",R.call(P["len"],v404),R.num("0")) and R.bin("==",R.call(P["len"],R.get(v404,R.num("1"))),R.num("0"))) then
local v405 = R.call(v346,R.get(v404,R.num("2")),v393,v394,R.bin("+",v395,R.num("1")))
for v406 in R.iter(R.call(v344,v405)) do
if true then
local v407 = v406

R.call(P["push_back"],v396,v407)
end end
v397 = R.assign(v397,R.bin("+",v397,R.num("1")))
else
R.call(P["push_back"],v396,v398)
v397 = R.assign(v397,R.bin("+",v397,R.num("1")))
end
else
local v408 = R.call(v342,v393,v398)
if R.bin("==",R.call(P["len"],v408),R.num("0")) then
R.call(P["push_back"],v396,v398)
v397 = R.assign(v397,R.bin("+",v397,R.num("1")))
elseif R.bin("==",R.call(P["len"],R.get(v408,R.num("1"))),R.num("0")) then
for v409 in R.iter(R.call(v346,R.get(v408,R.num("2")),v393,v394,R.bin("+",v395,R.num("1")))) do
if true then
local v410 = v409

R.call(P["push_back"],v396,v410)
end end
v397 = R.assign(v397,R.bin("+",v397,R.num("1")))
else
local v411 = R.call(P["len"],R.get(v408,R.num("1")))
local v412 = R.list()
local v413 = R.bin("+",v397,R.num("1"))
while (R.bin("<",R.call(P["len"],v412),v411) and R.bin("<",v413,R.call(P["len"],v392))) do
if ((R.bin("==",R.get(v392,v413),"'") and R.bin("<",R.bin("+",v413,R.num("1")),R.call(P["len"],v392))) and R.bin("==",R.get(v392,R.bin("+",v413,R.num("1"))),"(")) then
local v414 = R.call(v345,v392,R.bin("+",v413,R.num("1")))
R.call(P["push_back"],v412,R.call(v340,v392,v413,R.bin("+",v414,R.num("1"))))
v413 = R.assign(v413,R.bin("+",v414,R.num("1")))
else
R.call(P["push_back"],v412,R.list(R.get(v392,v413)))
v413 = R.assign(v413,R.bin("+",v413,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v412),v411) then
local v415 = R.list()
for v416 in R.iter(R.get(v408,R.num("2"))) do
if true then
local v417 = v416

local v418 = R.call(v343,R.get(v408,R.num("1")),v417)
if R.bin(">=",v418,R.num("0")) then
for v419 in R.iter(R.call(v346,R.get(v412,v418),v393,v394,R.bin("+",v395,R.num("1")))) do
if true then
local v420 = v419

R.call(P["push_back"],v415,v420)
end end
else
R.call(P["push_back"],v415,v417)
end
end end
for v421 in R.iter(R.call(v346,v415,v393,v394,R.bin("+",v395,R.num("1")))) do
if true then
local v422 = v421

R.call(P["push_back"],v396,v422)
end end
v397 = R.assign(v397,v413)
else
R.call(P["push_back"],v396,v398)
v397 = R.assign(v397,R.bin("+",v397,R.num("1")))
end
end
end
end
do return v396 end

end
return R.None
end end
error("no matching clause for expand_type_tokens") end)
v337["expand_type_tokens"] = v346
v347 = R.fn("ts_peek",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v423 = R.patternArg(A,K,0,"ts")

do
local v424 = R.get(v423,R.num("0"))
local v425 = R.get(v423,R.num("1"))
if R.bin("<",v425,R.call(P["len"],v424)) then
do return R.get(v424,v425) end
end
do return "" end

end
return R.None
end end
error("no matching clause for ts_peek") end)
v337["ts_peek"] = v347
v348 = R.fn("ts_next",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v426 = R.patternArg(A,K,0,"ts")

do
local v427 = R.call(v347,v426)
R.set(v426,R.num("1"),R.bin("+",R.get(v426,R.num("1")),R.num("1")))
do return v427 end

end
return R.None
end end
error("no matching clause for ts_next") end)
v337["ts_next"] = v348
v349 = R.fn("parse_type_union",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v428 = R.patternArg(A,K,0,"ts")

do
local v429 = R.list(R.call(v350,v428,R.call(v348,v428)))
while R.bin("==",R.call(v347,v428),"|") do
R.call(v348,v428)
R.call(P["push_back"],v429,R.call(v350,v428,R.call(v348,v428)))
end
if R.bin("==",R.call(P["len"],v429),R.num("1")) then
do return R.get(v429,R.num("0")) end
end
do return R.list("type","|",v429,R.list()) end

end
return R.None
end end
error("no matching clause for parse_type_union") end)
v337["parse_type_union"] = v349
v350 = R.fn("parse_type_from",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts","first"},false,false) then
local v430 = R.patternArg(A,K,0,"ts")
local v431 = R.patternArg(A,K,1,"first")

do
local v432 = R.list()
local v433 = R.list()
local v434 = (((R.bin("==",v431,"List") or R.bin("==",v431,"Option")) or R.bin("==",v431,"Iterable")) or R.bin("==",v431,"Iterator"))
while R.call(v339,R.call(v347,v430)) do
local v435 = R.call(v348,v430)
local v436 = R.list()
if (R.bin("==",v435,"'") and R.bin("==",R.call(v347,v430),"(")) then
R.call(v348,v430)
v436 = R.assign(v436,R.call(v349,v430))
if R.bin("==",R.call(v347,v430),")") then
R.call(v348,v430)
end
elseif v434 then
v436 = R.assign(v436,R.call(v350,v430,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v435,R.num("2"),R.call(P["len"],v435))))
else
v436 = R.assign(v436,R.list("type",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v435,R.num("2"),R.call(P["len"],v435)),R.list(),R.list()))
end
R.call(P["push_back"],v432,v436)
if v434 then
break
end
end
if R.bin("==",R.call(v347,v430),"%") then
R.call(v348,v430)
if R.bin("==",R.call(v347,v430),"{") then
R.call(v348,v430)
end
while (R.bin("!=",R.call(v347,v430),"}") and R.bin("!=",R.call(v347,v430),"")) do
R.call(P["push_back"],v433,R.call(v348,v430))
if R.bin("==",R.call(v347,v430),",") then
R.call(v348,v430)
end
end
if R.bin("==",R.call(v347,v430),"}") then
R.call(v348,v430)
end
end
if R.bin("==",R.call(v347,v430),"?") then
R.call(v348,v430)
v431 = R.assign(v431,R.bin("+",v431,"?"))
end
do return R.list("type",v431,v432,v433) end

end
return R.None
end end
error("no matching clause for parse_type_from") end)
v337["parse_type_from"] = v350
v351 = R.fn("hex_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v437 = R.patternArg(A,K,0,"n")

do
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v437,R.num("1")),R.bin("+",v437,R.num("1"))) end

end
return R.None
end end
error("no matching clause for hex_digit") end)
v337["hex_digit"] = v351
v352 = R.fn("encode_map_key",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"k"},false,false) then
local v438 = R.patternArg(A,K,0,"k")

do
if R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v438,R.num("1"),R.num("1")),"\"") then
do return v438 end
end
local v439 = "s"
local v440 = R.num("2")
local v441 = R.bin("-",R.call(P["len"],v438),R.num("1"))
while R.bin("<=",v440,v441) do
local v442 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v438,v440)
if (R.bin("==",v442,R.num("92")) and R.bin("<=",R.bin("+",v440,R.num("1")),v441)) then
v440 = R.assign(v440,R.bin("+",v440,R.num("1")))
v442 = R.assign(v442,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v438,v440))
if R.bin("==",v442,R.num("110")) then
v442 = R.assign(v442,R.num("10"))
elseif R.bin("==",v442,R.num("116")) then
v442 = R.assign(v442,R.num("9"))
elseif R.bin("==",v442,R.num("114")) then
v442 = R.assign(v442,R.num("13"))
end
end
local v443 = R.num("0")
local v444 = v442
while R.bin(">=",v444,R.num("16")) do
v444 = R.assign(v444,R.bin("-",v444,R.num("16")))
v443 = R.assign(v443,R.bin("+",v443,R.num("1")))
end
v439 = R.assign(v439,R.bin("+",R.bin("+",v439,R.call(v351,v443)),R.call(v351,v444)))
v440 = R.assign(v440,R.bin("+",v440,R.num("1")))
end
do return v439 end

end
return R.None
end end
error("no matching clause for encode_map_key") end)
v337["encode_map_key"] = v352
v353 = R.fn("encode_type_node",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","vars","is_arg"},false,false) then
local v445 = R.patternArg(A,K,0,"node")
local v446 = R.patternArg(A,K,1,"vars")
local v447 = R.patternArg(A,K,2,"is_arg")

do
local v448 = R.get(v445,R.num("1"))
if (v447 and R.call(v338,v446,R.bin("+","'",v448))) then
do return R.bin("+","'",v448) end
end
local v449 = R.get(v445,R.num("2"))
local v450 = R.get(v445,R.num("3"))
if R.bin(">",R.call(P["len"],v450),R.num("0")) then
local v451 = R.list()
for v452 in R.iter(v450) do
if true then
local v453 = v452

R.call(P["push_back"],v451,R.call(v352,v453))
end end
do return R.bin("+",R.bin("+",R.bin("+",v448,"%{"),R.call(P["join"],v451,",")),"}") end
end
if R.bin("==",R.call(P["len"],v449),R.num("0")) then
do return v448 end
end
local v454 = R.list()
for v455 in R.iter(v449) do
if true then
local v456 = v455

R.call(P["push_back"],v454,R.call(v353,v456,v446,true))
end end
if R.bin("==",v448,"|") then
do return R.call(P["join"],v454,"|") end
end
do return R.bin("+",R.bin("+",R.bin("+",v448,"["),R.call(P["join"],v454,",")),"]") end

end
return R.None
end end
error("no matching clause for encode_type_node") end)
v337["encode_type_node"] = v353
v354 = R.fn("type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v457 = R.patternArg(A,K,0,"tokens")
local v458 = R.patternArg(A,K,1,"aliases")
local v459 = R.patternArg(A,K,2,"vars")

do
local v460 = R.call(v341,v457)
do return R.call(v346,v460,v458,v459,R.num("0")) end

end
return R.None
end end
error("no matching clause for type_tokens") end)
v337["type_tokens"] = v354
v355 = R.fn("type_encode",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v461 = R.patternArg(A,K,0,"tokens")
local v462 = R.patternArg(A,K,1,"aliases")
local v463 = R.patternArg(A,K,2,"vars")

do
local v464 = R.call(v354,v461,v462,v463)
if R.bin("==",R.call(P["len"],v464),R.num("0")) then
do return "" end
end
local v465 = R.list(v464,R.num("0"))
local v466 = R.call(v349,v465)
do return R.call(v353,v466,v463,false) end

end
return R.None
end end
error("no matching clause for type_encode") end)
v337["type_encode"] = v355
v356 = R.fn("type_display",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v467 = R.patternArg(A,K,0,"tokens")
local v468 = R.patternArg(A,K,1,"aliases")
local v469 = R.patternArg(A,K,2,"vars")

do
local v470 = R.call(v354,v467,v468,v469)
do return R.call(P["join"],v470,"") end

end
return R.None
end end
error("no matching clause for type_display") end)
v337["type_display"] = v356
local v471 = {__module=true}
local v472
local v473
local v474
local v475
local v476
local v477
local v478
local v479
local v480
local v481
local v482
local v483
local v484
local v485
local v486
local v487
local v488
local v489
local v490
local v491
local v492
local v493
local v494
local v495
local v496
local v497
local v498
local v499
local v500
local v501
local v502
local v503
local v504
local v505
local v506
local v507
local v508
local v509
local v510
local v511
local v512
local v513
local v514
local v515
local v516
local v517
local v518
local v519
local v520
local v521
local v522
v472 = R.fn("builtin_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list("Lua","print","str","Some","Ok","Err","filter","map","transform","size","len","empty","all","any","for_each","sum","reduce","fold","collect","enumerate","range","zip","keys","values","at","front","back","capacity","reserve","shrink_to_fit","insert","push_back","push_front","push","append","emplace_back","remove","pop_back","pop_front","pop","erase","clear","resize","extend","assign","slice","swap","reverse","sort","sorted","find_if","find","contains","count","split","join","lower","upper","trim","trim_start","trim_end","starts_with","ends_with","replace","utf8_len","utf8_chars","utf8_slice","is_some","is_none","is_ok","is_err","ok","err","unwrap","unwrap_err","expect","expect_err","unwrap_or","unwrap_or_else","map_err","and_then","or_else","or","ok_or","ok_or_else","is_some_and","is_ok_and","inspect","map_or","map_or_else","flatten","flat_map","filter_map","partition","group_by","unique","take","skip","take_while","skip_while","min_by","max_by","sort_by","index_of","sum_by","entries","has_key","get_or","merge","map_values","put","update","abs","min","max","clamp","floor","ceil","round","gcd","divmod","parse_int","parse_decimal","sqrt","pow","random","random_int","random_seed","cli_args","env","read_file","write_file","read_stdin","exit","path_join","path_dirname","path_basename","path_ext") end

end
return R.None
end end
error("no matching clause for builtin_list") end)
v471["builtin_list"] = v472
v473 = R.fn("in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v523 = R.patternArg(A,K,0,"items")
local v524 = R.patternArg(A,K,1,"want")

do
for v525 in R.iter(v523) do
if true then
local v526 = v525

if R.bin("==",v526,v524) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_list") end)
v471["in_list"] = v473
v474 = R.fn("is_builtin",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v527 = R.patternArg(A,K,0,"name")

do
do return R.call(v473,R.call(v472),v527) end

end
return R.None
end end
error("no matching clause for is_builtin") end)
v471["is_builtin"] = v474
v475 = R.fn("builtin_ref",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v528 = R.patternArg(A,K,0,"name")

do
if (((((R.bin("==",v528,"Lua") or R.bin("==",v528,"print")) or R.bin("==",v528,"str")) or R.bin("==",v528,"Some")) or R.bin("==",v528,"Ok")) or R.bin("==",v528,"Err")) then
do return R.bin("+",R.bin("+","R[",R.call(v495,v528)),"]") end
end
do return R.bin("+",R.bin("+","P[",R.call(v495,v528)),"]") end

end
return R.None
end end
error("no matching clause for builtin_ref") end)
v471["builtin_ref"] = v475
v476 = R.fn("is_user_fn",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v529 = R.patternArg(A,K,0,"name")
local v530 = R.patternArg(A,K,1,"ctx")

do
do return R.call(v473,R.get(v530,R.num("0")),v529) end

end
return R.None
end end
error("no matching clause for is_user_fn") end)
v471["is_user_fn"] = v476
v477 = R.fn("add_local_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"out","name"},false,false) then
local v531 = R.patternArg(A,K,0,"out")
local v532 = R.patternArg(A,K,1,"name")

do
if (not R.call(v473,v531,v532)) then
R.call(P["push_back"],v531,v532)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_local_name") end)
v471["add_local_name"] = v477
v478 = R.fn("collect_pat_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","out"},false,false) then
local v533 = R.patternArg(A,K,0,"pat")
local v534 = R.patternArg(A,K,1,"out")

do
local v535 = R.get(v533,R.num("0"))
if R.bin("==",v535,"pann") then
R.call(v478,R.get(v533,R.num("1")),v534)
elseif R.bin("==",v535,"pvar") then
R.call(v477,v534,R.get(v533,R.num("1")))
elseif R.bin("==",v535,"plist") then
for v536 in R.iter(R.get(v533,R.num("1"))) do
if true then
local v537 = v536

R.call(v478,v537,v534)
end end
for v538 in R.iter(R.get(v533,R.num("2"))) do
if true then
local v539 = v538

R.call(v478,v539,v534)
end end
elseif R.bin("==",v535,"ptag") then
for v540 in R.iter(R.get(v533,R.num("2"))) do
if true then
local v541 = v540

R.call(v478,v541,v534)
end end
elseif R.bin("==",v535,"ptuple") then
for v542 in R.iter(R.get(v533,R.num("1"))) do
if true then
local v543 = v542

R.call(v478,v543,v534)
end end
elseif R.bin("==",v535,"pmap") then
for v544 in R.iter(R.get(v533,R.num("2"))) do
if true then
local v545 = v544

R.call(v479,v545,v534)
end end
for v546 in R.iter(R.get(v533,R.num("3"))) do
if true then
local v547 = v546

R.call(v478,v547,v534)
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_pat_locals") end)
v471["collect_pat_locals"] = v478
v479 = R.fn("collect_expr_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","out"},false,false) then
local v548 = R.patternArg(A,K,0,"node")
local v549 = R.patternArg(A,K,1,"out")

do
local v550 = R.get(v548,R.num("0"))
if R.bin("==",v550,"closure") then
for v551 in R.iter(R.get(v548,R.num("1"))) do
if true then
local v552 = v551

R.call(v478,v552,v549)
end end
R.call(v480,R.get(v548,R.num("2")),v549)
elseif R.bin("==",v550,"ifexpr") then
for v553 in R.iter(R.get(v548,R.num("1"))) do
if true then
local v554 = v553

R.call(v479,R.get(v554,R.num("0")),v549)
R.call(v480,R.get(v554,R.num("1")),v549)
end end
R.call(v480,R.get(v548,R.num("2")),v549)
elseif R.bin("==",v550,"matchexpr") then
for v555 in R.iter(R.get(v548,R.num("1"))) do
if true then
local v556 = v555

R.call(v479,v556,v549)
end end
for v557 in R.iter(R.get(v548,R.num("2"))) do
if true then
local v558 = v557

R.call(v478,R.get(v558,R.num("0")),v549)
for v559 in R.iter(R.get(v558,R.num("1"))) do
if true then
local v560 = v559

R.call(v479,v560,v549)
end end
R.call(v480,R.get(v558,R.num("2")),v549)
end end
elseif R.bin("==",v550,"loopexpr") then
R.call(v479,R.get(v548,R.num("2")),v549)
if R.bin(">",R.call(P["len"],R.get(v548,R.num("3"))),R.num("0")) then
R.call(v478,R.get(v548,R.num("3")),v549)
end
if R.bin(">",R.call(P["len"],R.get(v548,R.num("4"))),R.num("0")) then
R.call(v479,R.get(v548,R.num("4")),v549)
end
R.call(v480,R.get(v548,R.num("5")),v549)
elseif R.bin("==",v550,"call") then
R.call(v479,R.get(v548,R.num("1")),v549)
for v561 in R.iter(R.get(v548,R.num("2"))) do
if true then
local v562 = v561

R.call(v479,v562,v549)
end end
elseif R.bin("==",v550,"field") then
R.call(v479,R.get(v548,R.num("1")),v549)
elseif R.bin("==",v550,"index") then
R.call(v479,R.get(v548,R.num("1")),v549)
R.call(v479,R.get(v548,R.num("2")),v549)
elseif (R.bin("==",v550,"list") or R.bin("==",v550,"tuple")) then
for v563 in R.iter(R.get(v548,R.num("1"))) do
if true then
local v564 = v563

R.call(v479,v564,v549)
end end
elseif R.bin("==",v550,"maplit") then
for v565 in R.iter(R.get(v548,R.num("2"))) do
if true then
local v566 = v565

R.call(v479,v566,v549)
end end
for v567 in R.iter(R.get(v548,R.num("3"))) do
if true then
local v568 = v567

R.call(v479,v568,v549)
end end
elseif R.bin("==",v550,"unary") then
R.call(v479,R.get(v548,R.num("2")),v549)
elseif R.bin("==",v550,"binary") then
R.call(v479,R.get(v548,R.num("2")),v549)
R.call(v479,R.get(v548,R.num("3")),v549)
elseif R.bin("==",v550,"propagate") then
R.call(v479,R.get(v548,R.num("1")),v549)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_expr_locals") end)
v471["collect_expr_locals"] = v479
v480 = R.fn("collect_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v569 = R.patternArg(A,K,0,"stmts")
local v570 = R.patternArg(A,K,1,"out")

do
for v571 in R.iter(v569) do
if true then
local v572 = v571

local v573 = R.get(v572,R.num("0"))
if R.bin("==",v573,"decl") then
R.call(v477,v570,R.get(v572,R.num("1")))
R.call(v479,R.get(v572,R.num("2")),v570)
elseif R.bin("==",v573,"decl_typed") then
R.call(v477,v570,R.get(v572,R.num("1")))
R.call(v479,R.get(v572,R.num("3")),v570)
elseif R.bin("==",v573,"destructure") then
R.call(v478,R.get(v572,R.num("1")),v570)
R.call(v479,R.get(v572,R.num("2")),v570)
elseif R.bin("==",v573,"labeled") then
R.call(v480,R.get(v572,R.num("2")),v570)
elseif R.bin("==",v573,"assign") then
if R.bin("==",R.get(R.get(v572,R.num("1")),R.num("0")),"var") then
R.call(v477,v570,R.get(R.get(v572,R.num("1")),R.num("1")))
end
R.call(v479,R.get(v572,R.num("2")),v570)
elseif R.bin("==",v573,"expr") then
R.call(v479,R.get(v572,R.num("1")),v570)
elseif R.bin("==",v573,"return") then
R.call(v479,R.get(v572,R.num("1")),v570)
elseif R.bin("==",v573,"break_value") then
R.call(v479,R.get(v572,R.num("1")),v570)
elseif R.bin("==",v573,"if") then
for v574 in R.iter(R.get(v572,R.num("1"))) do
if true then
local v575 = v574

R.call(v479,R.get(v575,R.num("0")),v570)
R.call(v480,R.get(v575,R.num("1")),v570)
end end
R.call(v480,R.get(v572,R.num("2")),v570)
elseif R.bin("==",v573,"while") then
R.call(v479,R.get(v572,R.num("1")),v570)
R.call(v480,R.get(v572,R.num("2")),v570)
elseif R.bin("==",v573,"for") then
R.call(v478,R.get(v572,R.num("1")),v570)
R.call(v479,R.get(v572,R.num("2")),v570)
R.call(v480,R.get(v572,R.num("3")),v570)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_stmt_locals") end)
v471["collect_stmt_locals"] = v480
v481 = R.fn("copy_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v576 = R.patternArg(A,K,0,"items")

do
local v577 = R.list()
for v578 in R.iter(v576) do
if true then
local v579 = v578

R.call(P["push_back"],v577,v579)
end end
do return v577 end

end
return R.None
end end
error("no matching clause for copy_list") end)
v471["copy_list"] = v481
v482 = R.fn("ctx_extra",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","idx"},false,false) then
local v580 = R.patternArg(A,K,0,"ctx")
local v581 = R.patternArg(A,K,1,"idx")

do
if R.bin(">",R.call(P["len"],v580),v581) then
do return R.get(v580,v581) end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ctx_extra") end)
v471["ctx_extra"] = v482
v483 = R.fn("var_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v582 = R.patternArg(A,K,0,"name")

do
if (R.bin(">",R.call(P["len"],v582),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v582,R.num("1"),R.num("1")),"$")) then
do return R.bin("+","priv_",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v582,R.num("2"),R.call(P["len"],v582))) end
end
do return v582 end

end
return R.None
end end
error("no matching clause for var_name") end)
v471["var_name"] = v483
v484 = R.fn("is_private_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v583 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">",R.call(P["len"],v583),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v583,R.num("1"),R.num("1")),"$")) end

end
return R.None
end end
error("no matching clause for is_private_name") end)
v471["is_private_name"] = v484
v485 = R.fn("lookup_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v584 = R.patternArg(A,K,0,"ctx")
local v585 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v584),R.num("10")) then
do return "" end
end
local v586 = R.get(v584,R.num("10"))
local v587 = R.bin("-",R.call(P["len"],v586),R.num("1"))
while R.bin(">=",v587,R.num("0")) do
if R.bin("==",R.get(R.get(v586,v587),R.num("0")),v585) then
do return R.get(R.get(v586,v587),R.num("1")) end
end
v587 = R.assign(v587,R.bin("-",v587,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for lookup_binding") end)
v471["lookup_binding"] = v485
v486 = R.fn("add_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v588 = R.patternArg(A,K,0,"ctx")
local v589 = R.patternArg(A,K,1,"name")
local v590 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v588,R.num("10")),R.list(v589,v590))
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_binding") end)
v471["add_binding"] = v486
v487 = R.fn("prealloc_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v591 = R.patternArg(A,K,0,"ctx")
local v592 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v591),R.num("12")) then
do return "" end
end
for v593 in R.iter(R.get(v591,R.num("12"))) do
if true then
local v594 = v593

if R.bin("==",R.get(v594,R.num("0")),v592) then
do return R.get(v594,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for prealloc_get") end)
v471["prealloc_get"] = v487
v488 = R.fn("prealloc_add",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v595 = R.patternArg(A,K,0,"ctx")
local v596 = R.patternArg(A,K,1,"name")
local v597 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v595,R.num("12")),R.list(v596,v597))
do return R["None"] end

end
return R.None
end end
error("no matching clause for prealloc_add") end)
v471["prealloc_add"] = v488
v489 = R.fn("fresh_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v598 = R.patternArg(A,K,0,"ctx")
local v599 = R.patternArg(A,K,1,"prefix")

do
local v600 = R.get(v598,R.num("11"))
local v601 = R.get(v600,R.num("0"))
R.set(v600,R.num("0"),R.bin("+",v601,R.num("1")))
do return R.bin("+",R.bin("+","_",v599),R.call(R["str"],v601)) end

end
return R.None
end end
error("no matching clause for fresh_name") end)
v471["fresh_name"] = v489
v490 = R.fn("child_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","extra"},false,false) then
local v602 = R.patternArg(A,K,0,"ctx")
local v603 = R.patternArg(A,K,1,"extra")

do
local v604 = R.call(v481,R.call(v482,v602,R.num("5")))
for v605 in R.iter(v603) do
if true then
local v606 = v605

R.call(v477,v604,v606)
end end
local v607 = R.call(v481,R.call(v482,v602,R.num("6")))
do return R.list(R.get(v602,R.num("0")),R.get(v602,R.num("1")),R.get(v602,R.num("2")),R.get(v602,R.num("3")),R.get(v602,R.num("4")),v604,v607,R.call(v481,R.call(v482,v602,R.num("7"))),R.call(v481,R.call(v482,v602,R.num("8"))),R.call(v481,R.call(v482,v602,R.num("9"))),R.call(v481,R.call(v482,v602,R.num("10"))),R.call(v482,v602,R.num("11")),R.call(v481,R.call(v482,v602,R.num("12")))) end

end
return R.None
end end
error("no matching clause for child_ctx") end)
v471["child_ctx"] = v490
v491 = R.fn("child_label_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v608 = R.patternArg(A,K,0,"ctx")
local v609 = R.patternArg(A,K,1,"label")

do
local v610 = R.call(v481,R.call(v482,v608,R.num("6")))
R.call(P["push_back"],v610,v609)
local v611 = R.call(v481,R.call(v482,v608,R.num("5")))
do return R.list(R.get(v608,R.num("0")),R.get(v608,R.num("1")),R.get(v608,R.num("2")),R.get(v608,R.num("3")),R.get(v608,R.num("4")),v611,v610,R.call(v481,R.call(v482,v608,R.num("7"))),R.call(v481,R.call(v482,v608,R.num("8"))),R.call(v481,R.call(v482,v608,R.num("9"))),R.call(v481,R.call(v482,v608,R.num("10"))),R.call(v482,v608,R.num("11")),R.call(v481,R.call(v482,v608,R.num("12")))) end

end
return R.None
end end
error("no matching clause for child_label_ctx") end)
v471["child_label_ctx"] = v491
v492 = R.fn("label_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v612 = R.patternArg(A,K,0,"ctx")
local v613 = R.patternArg(A,K,1,"label")

do
if R.bin("<=",R.call(P["len"],v612),R.num("6")) then
do return false end
end
for v614 in R.iter(R.get(v612,R.num("6"))) do
if true then
local v615 = v614

if R.bin("==",v615,v613) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_present") end)
v471["label_present"] = v492
v493 = R.fn("alias_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v616 = R.patternArg(A,K,0,"name")
local v617 = R.patternArg(A,K,1,"ctx")

do
for v618 in R.iter(R.get(v617,R.num("4"))) do
if true then
local v619 = v618

if R.bin("==",R.get(v619,R.num("0")),v616) then
do return R.get(v619,R.num("1")) end
end
end end
for v620 in R.iter(R.get(v617,R.num("1"))) do
if true then
local v621 = v620

if R.bin("==",R.get(v621,R.num("0")),v616) then
do return R.get(v621,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for alias_target") end)
v471["alias_target"] = v493
v494 = R.fn("module_field_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","field","ctx"},false,false) then
local v622 = R.patternArg(A,K,0,"root")
local v623 = R.patternArg(A,K,1,"field")
local v624 = R.patternArg(A,K,2,"ctx")

do
for v625 in R.iter(R.get(v624,R.num("2"))) do
if true then
local v626 = v625

if R.bin("==",R.get(v626,R.num("0")),v622) then
if R.call(v473,R.get(v626,R.num("1")),v623) then
do return R.bin("+",R.bin("+",R.bin("+","simp_",v622),"__"),v623) end
end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for module_field_target") end)
v471["module_field_target"] = v494
v495 = R.fn("lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v627 = R.patternArg(A,K,0,"s")

do
local v628 = R.list()
R.call(P["push_back"],v628,"\"")
local v629 = R.num("1")
local v630 = R.call(P["len"],v627)
while R.bin("<=",v629,v630) do
local v631 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v627,v629)
if R.bin("==",v631,R.num("34")) then
R.call(P["push_back"],v628,"\\\"")
elseif R.bin("==",v631,R.num("92")) then
R.call(P["push_back"],v628,"\\\\")
elseif R.bin("==",v631,R.num("10")) then
R.call(P["push_back"],v628,"\\n")
elseif R.bin("==",v631,R.num("13")) then
R.call(P["push_back"],v628,"\\r")
elseif R.bin("==",v631,R.num("9")) then
R.call(P["push_back"],v628,"\\t")
else
R.call(P["push_back"],v628,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v627,v629,v629))
end
v629 = R.assign(v629,R.bin("+",v629,R.num("1")))
end
R.call(P["push_back"],v628,"\"")
do return R.call(P["join"],v628,"") end

end
return R.None
end end
error("no matching clause for lua_quote") end)
v471["lua_quote"] = v495
v496 = R.fn("trim_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v632 = R.patternArg(A,K,0,"s")

do
local v633 = R.num("1")
local v634 = R.call(P["len"],v632)
while (R.bin("<=",v633,v634) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v632,v633),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v632,v633),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v632,v633),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v632,v633),R.num("13")))) do
v633 = R.assign(v633,R.bin("+",v633,R.num("1")))
end
while (R.bin(">=",v634,v633) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v632,v634),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v632,v634),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v632,v634),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v632,v634),R.num("13")))) do
v634 = R.assign(v634,R.bin("-",v634,R.num("1")))
end
if R.bin("<",v634,v633) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v632,v633,v634) end

end
return R.None
end end
error("no matching clause for trim_text") end)
v471["trim_text"] = v496
v497 = R.fn("interpolation_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","open_at","last"},false,false) then
local v635 = R.patternArg(A,K,0,"raw")
local v636 = R.patternArg(A,K,1,"open_at")
local v637 = R.patternArg(A,K,2,"last")

do
local v638 = R.num("1")
local v639 = R.bin("+",v636,R.num("1"))
local v640 = R.num("0")
while R.bin("<=",v639,v637) do
local v641 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v635,v639)
if R.bin("!=",v640,R.num("0")) then
if R.bin("==",v641,R.num("92")) then
v639 = R.assign(v639,R.bin("+",v639,R.num("2")))
elseif R.bin("==",v641,v640) then
v640 = R.assign(v640,R.num("0"))
v639 = R.assign(v639,R.bin("+",v639,R.num("1")))
else
v639 = R.assign(v639,R.bin("+",v639,R.num("1")))
end
elseif (R.bin("==",v641,R.num("34")) or R.bin("==",v641,R.num("96"))) then
v640 = R.assign(v640,v641)
v639 = R.assign(v639,R.bin("+",v639,R.num("1")))
elseif R.bin("==",v641,R.num("123")) then
v638 = R.assign(v638,R.bin("+",v638,R.num("1")))
v639 = R.assign(v639,R.bin("+",v639,R.num("1")))
elseif R.bin("==",v641,R.num("125")) then
v638 = R.assign(v638,R.bin("-",v638,R.num("1")))
if R.bin("==",v638,R.num("0")) then
do return v639 end
end
v639 = R.assign(v639,R.bin("+",v639,R.num("1")))
else
v639 = R.assign(v639,R.bin("+",v639,R.num("1")))
end
end
R.call(v49["fail"],"unterminated string interpolation")
do return v637 end

end
return R.None
end end
error("no matching clause for interpolation_end") end)
v471["interpolation_end"] = v497
v498 = R.fn("cg_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","ctx"},false,false) then
local v642 = R.patternArg(A,K,0,"raw")
local v643 = R.patternArg(A,K,1,"ctx")

do
local v644 = R.bin("-",R.call(P["len"],v642),R.num("1"))
local v645 = R.list()
local v646 = R.list()
local v647 = R.num("2")
while R.bin("<=",v647,v644) do
local v648 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v642,v647)
if R.bin("==",v648,R.num("92")) then
if R.bin(">",R.bin("+",v647,R.num("1")),v644) then
R.call(v49["fail"],"unterminated string escape")
end
local v649 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v642,R.bin("+",v647,R.num("1")))
if R.bin("==",v649,R.num("110")) then
R.call(P["push_back"],v646,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("10")))
elseif R.bin("==",v649,R.num("116")) then
R.call(P["push_back"],v646,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("9")))
elseif R.bin("==",v649,R.num("114")) then
R.call(P["push_back"],v646,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("13")))
elseif ((((((R.bin("==",v649,R.num("92")) or R.bin("==",v649,R.num("34"))) or R.bin("==",v649,R.num("39"))) or R.bin("==",v649,R.num("123"))) or R.bin("==",v649,R.num("125"))) or R.bin("==",v649,R.num("36"))) or R.bin("==",v649,R.num("35"))) then
R.call(P["push_back"],v646,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v649))
else
R.call(v49["fail"],R.bin("+","invalid string escape near ",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v642,v647,R.bin("+",v647,R.num("1")))))
end
v647 = R.assign(v647,R.bin("+",v647,R.num("2")))
elseif (R.bin("==",v648,R.num("123")) or (((R.bin("==",v648,R.num("36")) or R.bin("==",v648,R.num("35"))) and R.bin("<=",R.bin("+",v647,R.num("1")),v644)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v642,R.bin("+",v647,R.num("1"))),R.num("123")))) then
local v650 = v647
if (R.bin("==",v648,R.num("36")) or R.bin("==",v648,R.num("35"))) then
v650 = R.assign(v650,R.bin("+",v647,R.num("1")))
end
if R.bin(">",R.call(P["len"],v646),R.num("0")) then
R.call(P["push_back"],v645,R.call(v495,R.call(P["join"],v646,"")))
v646 = R.assign(v646,R.list())
end
local v651 = R.call(v497,v642,v650,v644)
local v652 = R.call(v496,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v642,R.bin("+",v650,R.num("1")),R.bin("-",v651,R.num("1"))))
if R.bin("==",v652,"") then
R.call(v49["fail"],"empty string interpolation")
end
local v653 = R.call(v1["lex"],v652)
local v654 = R.list(v653,R.num("0"),false,R.list())
local v655 = R.call(v49["parse_expr"],v654)
R.call(P["push_back"],v645,R.bin("+",R.bin("+","R.str(",R.call(v503,v655,v643)),")"))
v647 = R.assign(v647,R.bin("+",v651,R.num("1")))
else
R.call(P["push_back"],v646,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v642,v647,v647))
v647 = R.assign(v647,R.bin("+",v647,R.num("1")))
end
end
if R.bin(">",R.call(P["len"],v646),R.num("0")) then
R.call(P["push_back"],v645,R.call(v495,R.call(P["join"],v646,"")))
end
if R.bin("==",R.call(P["len"],v645),R.num("0")) then
do return "\"\"" end
end
if R.bin("==",R.call(P["len"],v645),R.num("1")) then
do return R.get(v645,R.num("0")) end
end
do return R.bin("+",R.bin("+","(",R.call(P["join"],v645," .. ")),")") end

end
return R.None
end end
error("no matching clause for cg_string") end)
v471["cg_string"] = v498
v499 = R.fn("spaces",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"level"},false,false) then
local v656 = R.patternArg(A,K,0,"level")

do
local v657 = R.list()
local v658 = R.num("0")
while R.bin("<",v658,v656) do
R.call(P["push_back"],v657,"    ")
v658 = R.assign(v658,R.bin("+",v658,R.num("1")))
end
do return R.call(P["join"],v657,"") end

end
return R.None
end end
error("no matching clause for spaces") end)
v471["spaces"] = v499
v500 = R.fn("cg_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","body","level","ctx"},false,false) then
local v659 = R.patternArg(A,K,0,"lines")
local v660 = R.patternArg(A,K,1,"body")
local v661 = R.patternArg(A,K,2,"level")
local v662 = R.patternArg(A,K,3,"ctx")

do
local v663 = R.num("0")
while R.bin("<",v663,R.call(P["len"],v660)) do
local v664 = R.get(v660,v663)
if (R.bin("==",v663,R.bin("-",R.call(P["len"],v660),R.num("1"))) and R.bin("==",R.get(v664,R.num("0")),"expr")) then
R.call(P["push_back"],v659,R.bin("+",R.bin("+",R.bin("+",R.call(v499,v661),"do return "),R.call(v503,R.get(v664,R.num("1")),v662))," end"))
else
R.call(v505,v659,v664,v661,v662)
end
v663 = R.assign(v663,R.bin("+",v663,R.num("1")))
end
R.call(P["push_back"],v659,R.bin("+",R.call(v499,v661),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_closure_body") end)
v471["cg_closure_body"] = v500
v501 = R.fn("cg_closure",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v665 = R.patternArg(A,K,0,"node")
local v666 = R.patternArg(A,K,1,"ctx")

do
local v667 = R.get(v665,R.num("1"))
local v668 = R.get(v665,R.num("2"))
local v669 = R.list()
for v670 in R.iter(v667) do
if true then
local v671 = v670

R.call(v478,v671,v669)
end end
R.call(v480,v668,v669)
local v672 = R.call(v490,v666,v669)
R.set(v672,R.num("7"),R.list())
R.set(v672,R.num("8"),R.list())
local v673 = R.list()
for v674 in R.iter(v667) do
if true then
local v675 = v674

R.call(P["push_back"],v673,R.call(v512,v675))
end end
local v676 = R.bin("+",R.bin("+","{",R.call(P["join"],v673,", ")),"}")
local v677 = R.list()
local v678 = R.list()
local v679 = R.list()
local v680 = R.num("0")
while R.bin("<",v680,R.call(P["len"],v667)) do
local v681 = R.call(v512,R.get(v667,v680))
local v682 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v680)),", "),v681),")")
local v683 = R.call(v513,R.get(v667,v680),v682,v679,v672)
if R.bin("!=",R.get(v683,R.num("0")),"true") then
R.call(P["push_back"],v677,R.get(v683,R.num("0")))
end
for v684 in R.iter(R.get(v683,R.num("1"))) do
if true then
local v685 = v684

R.call(P["push_back"],v678,v685)
end end
v680 = R.assign(v680,R.bin("+",v680,R.num("1")))
end
local v686 = R.bin("+",R.bin("+","R.patternArgs(A,K,",v676),",false,false)")
if R.bin(">",R.call(P["len"],v677),R.num("0")) then
v686 = R.assign(v686,R.bin("+",R.bin("+",v686," and "),R.call(P["join"],v677," and ")))
end
local v687 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v495,"<closure>")),",function(...) local A,K=R.args(...)"))
R.call(P["push_back"],v687,"    local G={}")
R.call(P["push_back"],v687,R.bin("+",R.bin("+","    if ",v686)," then"))
for v688 in R.iter(v678) do
if true then
local v689 = v688

R.call(P["push_back"],v687,R.bin("+","        ",v689))
end end
R.call(v500,v687,v668,R.num("3"),v672)
R.call(P["push_back"],v687,"    end")
R.call(P["push_back"],v687,R.bin("+",R.bin("+","    error(",R.call(v495,"no matching clause for <closure>")),")"))
R.call(P["push_back"],v687,"end)")
do return R.call(P["join"],v687,"\n") end

end
return R.None
end end
error("no matching clause for cg_closure") end)
v471["cg_closure"] = v501
v502 = R.fn("cg_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args","ctx"},false,false) then
local v690 = R.patternArg(A,K,0,"args")
local v691 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v690),R.num("0")) then
do return "" end
end
local v692 = R.list()
for v693 in R.iter(v690) do
if true then
local v694 = v693

R.call(P["push_back"],v692,R.call(v503,v694,v691))
end end
do return R.bin("+",", ",R.call(P["join"],v692,", ")) end

end
return R.None
end end
error("no matching clause for cg_args") end)
v471["cg_args"] = v502
v503 = R.fn("cg_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v695 = R.patternArg(A,K,0,"node")
local v696 = R.patternArg(A,K,1,"ctx")

do
local v697 = R.get(v695,R.num("0"))
if R.bin("==",v697,"num") then
do return R.bin("+",R.bin("+","R.num(",R.call(v495,R.get(v695,R.num("1")))),")") end
end
if R.bin("==",v697,"str") then
local v698 = R.get(v695,R.num("1"))
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,R.num("1"),R.num("1")),"`") then
local v699 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v698,R.num("2"),R.bin("-",R.call(P["len"],v698),R.num("1")))
do return R.call(v495,v699) end
end
do return R.call(v498,v698,v696) end
end
if R.bin("==",v697,"bool") then
do return R.get(v695,R.num("1")) end
end
if R.bin("==",v697,"none") then
do return "R.None" end
end
if R.bin("==",v697,"atom") then
do return R.bin("+",R.bin("+","R.atom(",R.call(v495,R.get(v695,R.num("1")))),")") end
end
if R.bin("==",v697,"var") then
local v700 = R.get(v695,R.num("1"))
if (R.bin(">",R.call(P["len"],v696),R.num("5")) and R.call(v473,R.get(v696,R.num("5")),v700)) then
do return R.bin("+","v_",R.call(v483,v700)) end
end
local v701 = R.call(v485,v696,v700)
if R.bin("!=",v701,"") then
do return v701 end
end
local v702 = R.call(v493,v700,v696)
if R.bin("!=",v702,"") then
do return v702 end
end
if R.call(v476,v700,v696) then
do return R.bin("+","simp_",v700) end
end
if R.call(v474,v700) then
do return R.call(v475,v700) end
end
do return R.bin("+","v_",R.call(v483,v700)) end
end
if R.bin("==",v697,"list") then
local v703 = R.get(v695,R.num("1"))
local v704 = R.list()
for v705 in R.iter(v703) do
if true then
local v706 = v705

R.call(P["push_back"],v704,R.call(v503,v706,v696))
end end
do return R.bin("+",R.bin("+","R.list(",R.call(P["join"],v704,", ")),")") end
end
if R.bin("==",v697,"tuple") then
local v707 = R.get(v695,R.num("1"))
local v708 = R.list()
for v709 in R.iter(v707) do
if true then
local v710 = v709

R.call(P["push_back"],v708,R.call(v503,v710,v696))
end end
do return R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v708,", ")),")") end
end
if R.bin("==",v697,"propagate") then
do return R.bin("+",R.bin("+","R.propagate(",R.call(v503,R.get(v695,R.num("1")),v696)),")") end
end
if R.bin("==",v697,"field") then
local v711 = R.get(v695,R.num("1"))
if (R.bin("==",R.get(v711,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v696),R.num("5")) and R.call(v473,R.get(v696,R.num("5")),R.get(v711,R.num("1")))))) then
local v712 = R.call(v494,R.get(v711,R.num("1")),R.get(v695,R.num("2")),v696)
if R.bin("!=",v712,"") then
do return v712 end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",R.call(v503,R.get(v695,R.num("1")),v696)),", "),R.call(v495,R.get(v695,R.num("2")))),")") end
end
if R.bin("==",v697,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v503,R.get(v695,R.num("1")),v696)),", "),R.call(v503,R.get(v695,R.num("2")),v696)),")") end
end
if R.bin("==",v697,"call") then
local v713 = R.get(v695,R.num("1"))
if R.bin("==",R.get(v713,R.num("0")),"field") then
local v714 = R.get(v713,R.num("1"))
local v715 = R.get(v713,R.num("2"))
if (R.bin("==",R.get(v714,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v696),R.num("5")) and R.call(v473,R.get(v696,R.num("5")),R.get(v714,R.num("1")))))) then
local v716 = R.call(v494,R.get(v714,R.num("1")),v715,v696)
if R.bin("!=",v716,"") then
do return R.bin("+",R.bin("+",R.bin("+","R.call(",v716),R.call(v502,R.get(v695,R.num("2")),v696)),")") end
end
end
local v717 = R.bin("+","v_",R.call(v483,v715))
if (R.bin(">",R.call(P["len"],v696),R.num("5")) and R.call(v473,R.get(v696,R.num("5")),v715)) then
v717 = R.assign(v717,R.bin("+","v_",R.call(v483,v715)))
else
local v718 = R.call(v485,v696,v715)
if R.bin("!=",v718,"") then
v717 = R.assign(v717,v718)
else
local v719 = R.call(v493,v715,v696)
if R.bin("!=",v719,"") then
v717 = R.assign(v717,v719)
elseif R.call(v476,v715,v696) then
v717 = R.assign(v717,R.bin("+","simp_",v715))
elseif R.call(v474,v715) then
v717 = R.assign(v717,R.call(v475,v715))
end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.dot(",R.call(v503,v714,v696)),", "),R.call(v495,v715)),", "),v717),R.call(v502,R.get(v695,R.num("2")),v696)),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v503,v713,v696)),R.call(v502,R.get(v695,R.num("2")),v696)),")") end
end
if R.bin("==",v697,"closure") then
do return R.call(v501,v695,v696) end
end
if R.bin("==",v697,"maplit") then
local v720 = R.get(v695,R.num("1"))
local v721 = R.get(v695,R.num("2"))
local v722 = R.get(v695,R.num("3"))
local v723 = R.list()
local v724 = R.num("0")
while R.bin("<",v724,R.call(P["len"],v721)) do
R.call(P["push_back"],v723,R.call(v503,R.get(v721,v724),v696))
R.call(P["push_back"],v723,R.call(v503,R.get(v722,v724),v696))
v724 = R.assign(v724,R.bin("+",v724,R.num("1")))
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.map(",R.call(v495,v720)),",{"),R.call(P["join"],v723,",")),"})") end
end
if R.bin("==",v697,"ifexpr") then
do return R.call(v507,v695,v696) end
end
if R.bin("==",v697,"matchexpr") then
do return R.call(v508,v695,v696) end
end
if R.bin("==",v697,"loopexpr") then
do return R.call(v509,v695,v696) end
end
if R.bin("==",v697,"unary") then
local v725 = R.get(v695,R.num("1"))
local v726 = R.call(v503,R.get(v695,R.num("2")),v696)
if (R.bin("==",v725,"not") or R.bin("==",v725,"!")) then
do return R.bin("+",R.bin("+","(not ",v726),")") end
end
if R.bin("==",v725,"-") then
do return R.bin("+",R.bin("+","R.neg(",v726),")") end
end
do return v726 end
end
if R.bin("==",v697,"binary") then
local v727 = R.get(v695,R.num("1"))
local v728 = R.call(v503,R.get(v695,R.num("2")),v696)
local v729 = R.call(v503,R.get(v695,R.num("3")),v696)
if (R.bin("==",v727,"and") or R.bin("==",v727,"&&")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v728)," and "),v729),")") end
end
if (R.bin("==",v727,"or") or R.bin("==",v727,"||")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v728)," or "),v729),")") end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.bin(",R.call(v495,v727)),", "),v728),", "),v729),")") end
end
do return "R.None" end

end
return R.None
end end
error("no matching clause for cg_expr") end)
v471["cg_expr"] = v503
v504 = R.fn("cg_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v730 = R.patternArg(A,K,0,"lines")
local v731 = R.patternArg(A,K,1,"stmts")
local v732 = R.patternArg(A,K,2,"level")
local v733 = R.patternArg(A,K,3,"ctx")

do
for v734 in R.iter(v731) do
if true then
local v735 = v734

R.call(v505,v730,v735,v732,v733)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_body") end)
v471["cg_body"] = v504
v505 = R.fn("cg_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v736 = R.patternArg(A,K,0,"lines")
local v737 = R.patternArg(A,K,1,"node")
local v738 = R.patternArg(A,K,2,"level")
local v739 = R.patternArg(A,K,3,"ctx")

do
local v740 = R.call(v499,v738)
local v741 = R.get(v737,R.num("0"))
if R.bin("==",v741,"decl") then
if R.bin("==",v738,R.num("0")) then
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v740,"v_"),R.call(v483,R.get(v737,R.num("1"))))," = "),R.call(v503,R.get(v737,R.num("2")),v739)))
else
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v740,"local v_"),R.call(v483,R.get(v737,R.num("1"))))," = "),R.call(v503,R.get(v737,R.num("2")),v739)))
end
elseif R.bin("==",v741,"decl_typed") then
local v742 = R.call(v337["type_encode"],R.get(v737,R.num("2")),R.call(v482,v739,R.num("9")),R.call(v482,v739,R.num("7")))
local v743 = R.call(v337["type_display"],R.get(v737,R.num("2")),R.call(v482,v739,R.num("9")),R.call(v482,v739,R.num("7")))
local v744 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",R.call(v503,R.get(v737,R.num("3")),v739)),","),R.call(v495,v742)),",nil,"),R.call(v495,v743)),")")
if R.bin("==",v738,R.num("0")) then
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v740,"v_"),R.call(v483,R.get(v737,R.num("1"))))," = "),v744))
else
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v740,"local v_"),R.call(v483,R.get(v737,R.num("1"))))," = "),v744))
end
elseif R.bin("==",v741,"destructure") then
R.call(P["push_back"],v736,R.bin("+",R.bin("+",v740,"local _destructure = "),R.call(v503,R.get(v737,R.num("2")),v739)))
local v745 = R.list()
local v746 = R.call(v513,R.get(v737,R.num("1")),"_destructure",v745,v739)
if R.bin("!=",R.get(v746,R.num("0")),"true") then
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v740,"if not ("),R.get(v746,R.num("0"))),") then error("),R.call(v495,"pattern match failed")),") end"))
end
for v747 in R.iter(R.get(v746,R.num("1"))) do
if true then
local v748 = v747

R.call(P["push_back"],v736,R.bin("+",v740,v748))
end end
elseif R.bin("==",v741,"labeled") then
R.call(P["push_back"],v736,R.bin("+",v740,"do"))
R.call(P["push_back"],v736,R.bin("+",v740,"    local unused = (function()"))
local v749 = R.call(v491,v739,R.get(v737,R.num("1")))
R.call(v504,v736,R.get(v737,R.num("2")),R.bin("+",v738,R.num("2")),v749)
R.call(P["push_back"],v736,R.bin("+",v740,"    end)()"))
R.call(P["push_back"],v736,R.bin("+",v740,"end"))
elseif R.bin("==",v741,"break_label") then
if R.call(v492,v739,R.get(v737,R.num("1"))) then
R.call(P["push_back"],v736,R.bin("+",v740,"do return end"))
else
R.call(v49["fail"],R.bin("+","unknown break label ",R.get(v737,R.num("1"))))
end
elseif R.bin("==",v741,"assign") then
local v750 = R.get(v737,R.num("1"))
if R.bin("==",R.get(v750,R.num("0")),"var") then
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v740,"v_"),R.call(v483,R.get(v750,R.num("1"))))," = "),R.call(v503,R.get(v737,R.num("2")),v739)))
elseif R.bin("==",R.get(v750,R.num("0")),"index") then
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v740,"R.set("),R.call(v503,R.get(v750,R.num("1")),v739)),", "),R.call(v503,R.get(v750,R.num("2")),v739)),", "),R.call(v503,R.get(v737,R.num("2")),v739)),")"))
else
R.call(v49["fail"],"unsupported assignment target")
end
elseif R.bin("==",v741,"expr") then
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",v740,"do local unused = "),R.call(v503,R.get(v737,R.num("1")),v739))," end"))
elseif R.bin("==",v741,"return") then
local v751 = R.call(v503,R.get(v737,R.num("1")),v739)
if R.bin(">",R.call(P["len"],R.call(v482,v739,R.num("8"))),R.num("0")) then
local v752 = R.call(v337["type_encode"],R.get(v739,R.num("8")),R.call(v482,v739,R.num("9")),R.call(v482,v739,R.num("7")))
local v753 = R.call(v337["type_display"],R.get(v739,R.num("8")),R.call(v482,v739,R.num("9")),R.call(v482,v739,R.num("7")))
v751 = R.assign(v751,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",v751),","),R.call(v495,v752)),",G,"),R.call(v495,v753)),")"))
end
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",v740,"do return "),v751)," end"))
elseif R.bin("==",v741,"break") then
R.call(P["push_back"],v736,R.bin("+",v740,"do break end"))
elseif R.bin("==",v741,"break_value") then
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",v740,"do _result = "),R.call(v503,R.get(v737,R.num("1")),v739)),"; break end"))
elseif R.bin("==",v741,"if") then
local v754 = R.get(v737,R.num("1"))
local v755 = R.get(v737,R.num("2"))
local v756 = true
for v757 in R.iter(v754) do
if true then
local v758 = v757

if v756 then
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",v740,"if "),R.call(v503,R.get(v758,R.num("0")),v739))," then"))
v756 = R.assign(v756,false)
else
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",v740,"elseif "),R.call(v503,R.get(v758,R.num("0")),v739))," then"))
end
R.call(v504,v736,R.get(v758,R.num("1")),R.bin("+",v738,R.num("1")),v739)
end end
if R.bin(">",R.call(P["len"],v755),R.num("0")) then
R.call(P["push_back"],v736,R.bin("+",v740,"else"))
R.call(v504,v736,v755,R.bin("+",v738,R.num("1")),v739)
end
R.call(P["push_back"],v736,R.bin("+",v740,"end"))
elseif R.bin("==",v741,"while") then
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",v740,"while "),R.call(v503,R.get(v737,R.num("1")),v739))," do"))
R.call(v504,v736,R.get(v737,R.num("2")),R.bin("+",v738,R.num("1")),v739)
R.call(P["push_back"],v736,R.bin("+",v740,"end"))
elseif R.bin("==",v741,"for") then
local v759 = R.call(v503,R.get(v737,R.num("2")),v739)
if (R.bin(">",R.call(P["len"],v737),R.num("4")) and R.get(v737,R.num("4"))) then
v759 = R.assign(v759,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v759),")"))
end
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",v740,"for _item in R.iter("),v759),") do"))
local v760 = R.list()
local v761 = R.call(v513,R.get(v737,R.num("1")),"_item",v760,v739)
if R.bin("!=",R.get(v761,R.num("0")),"true") then
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",v740,"    if "),R.get(v761,R.num("0")))," then"))
for v762 in R.iter(R.get(v761,R.num("1"))) do
if true then
local v763 = v762

R.call(P["push_back"],v736,R.bin("+",R.bin("+",v740,"        "),v763))
end end
R.call(v504,v736,R.get(v737,R.num("3")),R.bin("+",v738,R.num("2")),v739)
R.call(P["push_back"],v736,R.bin("+",v740,"    end"))
else
for v764 in R.iter(R.get(v761,R.num("1"))) do
if true then
local v765 = v764

R.call(P["push_back"],v736,R.bin("+",R.bin("+",v740,"    "),v765))
end end
R.call(v504,v736,R.get(v737,R.num("3")),R.bin("+",v738,R.num("1")),v739)
end
R.call(P["push_back"],v736,R.bin("+",v740,"end"))
elseif R.bin("==",v741,"mod") then
local v766 = R.call(v487,v739,R.get(v737,R.num("1")))
if R.bin("==",v766,"") then
v766 = R.assign(v766,R.call(v489,v739,"mod"))
R.call(P["push_back"],v736,R.bin("+",R.bin("+",v740,"local "),v766))
end
R.call(v486,v739,R.get(v737,R.num("1")),v766)
R.call(P["push_back"],v736,R.bin("+",v740,"do"))
R.call(P["push_back"],v736,R.bin("+",R.bin("+",R.bin("+",v740,"    "),v766)," = {__module=true}"))
local v767 = R.list()
R.call(v480,R.get(v737,R.num("2")),v767)
local v768 = R.call(v490,v739,v767)
R.set(v768,R.num("12"),R.list())
R.call(v519,v736,v766,R.get(v737,R.num("2")),R.bin("+",v738,R.num("1")),v768)
R.call(P["push_back"],v736,R.bin("+",v740,"end"))
elseif R.bin("==",v741,"use") then
R.call(v518,R.get(v737,R.num("1")),v739)
elseif R.bin("==",v741,"fun") then
do return R["None"] end
elseif R.bin("==",v741,"use_legacy") then
do return R["None"] end
elseif R.bin("==",v741,"typedef") then
do return R["None"] end
else
R.call(v49["fail"],R.bin("+","unsupported statement ",v741))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_stmt") end)
v471["cg_stmt"] = v505
v506 = R.fn("cg_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v769 = R.patternArg(A,K,0,"lines")
local v770 = R.patternArg(A,K,1,"stmts")
local v771 = R.patternArg(A,K,2,"level")
local v772 = R.patternArg(A,K,3,"ctx")

do
local v773 = R.num("0")
while R.bin("<",v773,R.call(P["len"],v770)) do
if (R.bin("==",v773,R.bin("-",R.call(P["len"],v770),R.num("1"))) and R.bin("==",R.get(R.get(v770,v773),R.num("0")),"expr")) then
R.call(P["push_back"],v769,R.bin("+",R.bin("+",R.bin("+",R.call(v499,v771),"do return "),R.call(v503,R.get(R.get(v770,v773),R.num("1")),v772))," end"))
else
R.call(v505,v769,R.get(v770,v773),v771,v772)
end
v773 = R.assign(v773,R.bin("+",v773,R.num("1")))
end
R.call(P["push_back"],v769,R.bin("+",R.call(v499,v771),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_branch_body") end)
v471["cg_branch_body"] = v506
v507 = R.fn("cg_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v774 = R.patternArg(A,K,0,"node")
local v775 = R.patternArg(A,K,1,"ctx")

do
local v776 = R.list("(function()")
local v777 = R.get(v774,R.num("1"))
local v778 = R.get(v774,R.num("2"))
local v779 = true
for v780 in R.iter(v777) do
if true then
local v781 = v780

if v779 then
R.call(P["push_back"],v776,R.bin("+",R.bin("+","    if ",R.call(v503,R.get(v781,R.num("0")),v775))," then"))
v779 = R.assign(v779,false)
else
R.call(P["push_back"],v776,R.bin("+",R.bin("+","    elseif ",R.call(v503,R.get(v781,R.num("0")),v775))," then"))
end
R.call(v506,v776,R.get(v781,R.num("1")),R.num("2"),v775)
end end
if R.bin(">",R.call(P["len"],v778),R.num("0")) then
R.call(P["push_back"],v776,"    else")
R.call(v506,v776,v778,R.num("2"),v775)
end
R.call(P["push_back"],v776,"    end")
R.call(P["push_back"],v776,"    do return R.None end")
R.call(P["push_back"],v776,"end)()")
do return R.call(P["join"],v776,"\n") end

end
return R.None
end end
error("no matching clause for cg_if_expr") end)
v471["cg_if_expr"] = v507
v508 = R.fn("cg_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v782 = R.patternArg(A,K,0,"node")
local v783 = R.patternArg(A,K,1,"ctx")

do
local v784 = R.list("(function()")
local v785 = R.get(v782,R.num("1"))
local v786 = R.call(v503,R.get(v785,R.num("0")),v783)
if R.bin(">",R.call(P["len"],v785),R.num("1")) then
local v787 = R.list()
for v788 in R.iter(v785) do
if true then
local v789 = v788

R.call(P["push_back"],v787,R.call(v503,v789,v783))
end end
v786 = R.assign(v786,R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v787,", ")),")"))
end
R.call(P["push_back"],v784,R.bin("+","    local _match_val = ",v786))
for v790 in R.iter(R.get(v782,R.num("2"))) do
if true then
local v791 = v790

local v792 = R.get(v791,R.num("0"))
local v793 = R.get(v791,R.num("1"))
local v794 = R.get(v791,R.num("2"))
local v795 = R.list()
local v796 = R.call(v513,v792,"_match_val",v795,v783)
local v797 = R.get(v796,R.num("0"))
local v798 = R.get(v796,R.num("1"))
R.call(P["push_back"],v784,R.bin("+",R.bin("+","    if ",v797)," then"))
for v799 in R.iter(v798) do
if true then
local v800 = v799

R.call(P["push_back"],v784,R.bin("+","        ",v800))
end end
if R.bin(">",R.call(P["len"],v793),R.num("0")) then
R.call(P["push_back"],v784,R.bin("+",R.bin("+","        if ",R.call(v503,R.get(v793,R.num("0")),v783))," then"))
R.call(v506,v784,v794,R.num("3"),v783)
R.call(P["push_back"],v784,"        end")
else
R.call(v506,v784,v794,R.num("2"),v783)
end
R.call(P["push_back"],v784,"    end")
end end
R.call(P["push_back"],v784,"    do return R.None end")
R.call(P["push_back"],v784,"end)()")
do return R.call(P["join"],v784,"\n") end

end
return R.None
end end
error("no matching clause for cg_match_expr") end)
v471["cg_match_expr"] = v508
v509 = R.fn("cg_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v801 = R.patternArg(A,K,0,"node")
local v802 = R.patternArg(A,K,1,"ctx")

do
local v803 = R.list("(function()","    local _result = R.None")
local v804 = R.get(v801,R.num("1"))
local v805 = R.get(v801,R.num("2"))
local v806 = R.get(v801,R.num("3"))
local v807 = R.get(v801,R.num("4"))
local v808 = R.get(v801,R.num("5"))
if R.bin("==",v804,"while") then
R.call(P["push_back"],v803,R.bin("+",R.bin("+","    while ",R.call(v503,v805,v802))," do"))
R.call(v504,v803,v808,R.num("2"),v802)
R.call(P["push_back"],v803,"    end")
elseif R.bin("==",v804,"loop") then
R.call(P["push_back"],v803,"    while true do")
R.call(v504,v803,v808,R.num("2"),v802)
R.call(P["push_back"],v803,"    end")
else
local v809 = R.call(v503,v807,v802)
if R.bin("==",v804,"efor") then
v809 = R.assign(v809,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v809),")"))
end
R.call(P["push_back"],v803,R.bin("+",R.bin("+","    for _item in R.iter(",v809),") do"))
local v810 = R.list()
local v811 = R.call(v513,v806,"_item",v810,v802)
local v812 = R.get(v811,R.num("0"))
local v813 = R.get(v811,R.num("1"))
if R.bin("!=",v812,"true") then
R.call(P["push_back"],v803,R.bin("+",R.bin("+","        if ",v812)," then"))
for v814 in R.iter(v813) do
if true then
local v815 = v814

R.call(P["push_back"],v803,R.bin("+","            ",v815))
end end
R.call(v504,v803,v808,R.num("3"),v802)
R.call(P["push_back"],v803,"        end")
else
for v816 in R.iter(v813) do
if true then
local v817 = v816

R.call(P["push_back"],v803,R.bin("+","        ",v817))
end end
R.call(v504,v803,v808,R.num("2"),v802)
end
R.call(P["push_back"],v803,"    end")
end
R.call(P["push_back"],v803,"    do return _result end")
R.call(P["push_back"],v803,"end)()")
do return R.call(P["join"],v803,"\n") end

end
return R.None
end end
error("no matching clause for cg_loop_expr") end)
v471["cg_loop_expr"] = v509
v510 = R.fn("seen_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"seen","name"},false,false) then
local v818 = R.patternArg(A,K,0,"seen")
local v819 = R.patternArg(A,K,1,"name")

do
for v820 in R.iter(v818) do
if true then
local v821 = v820

if R.bin("==",R.get(v821,R.num("0")),v819) then
do return R.get(v821,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for seen_find") end)
v471["seen_find"] = v510
v511 = R.fn("unwrap_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v822 = R.patternArg(A,K,0,"pat")

do
if R.bin("==",R.get(v822,R.num("0")),"pann") then
do return R.call(v511,R.get(v822,R.num("1"))) end
end
do return v822 end

end
return R.None
end end
error("no matching clause for unwrap_pattern") end)
v471["unwrap_pattern"] = v511
v512 = R.fn("pat_arg_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v823 = R.patternArg(A,K,0,"pat")

do
local v824 = R.call(v511,v823)
if R.bin("==",R.get(v824,R.num("0")),"pvar") then
do return R.call(v495,R.get(v824,R.num("1"))) end
end
do return "false" end

end
return R.None
end end
error("no matching clause for pat_arg_name") end)
v471["pat_arg_name"] = v512
v513 = R.fn("pat_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","val","seen","ctx"},false,false) then
local v825 = R.patternArg(A,K,0,"pat")
local v826 = R.patternArg(A,K,1,"val")
local v827 = R.patternArg(A,K,2,"seen")
local v828 = R.patternArg(A,K,3,"ctx")

do
local v829 = R.get(v825,R.num("0"))
if R.bin("==",v829,"pann") then
local v830 = R.call(v337["type_encode"],R.get(v825,R.num("2")),R.call(v482,v828,R.num("9")),R.call(v482,v828,R.num("7")))
local v831 = R.call(v513,R.get(v825,R.num("1")),v826,v827,v828)
local v832 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternTyped(",v826),", "),R.call(v495,v830)),", G)")
if R.bin("!=",R.get(v831,R.num("0")),"true") then
v832 = R.assign(v832,R.bin("+",R.bin("+",v832," and "),R.get(v831,R.num("0"))))
end
do return R.list(v832,R.get(v831,R.num("1"))) end
end
if R.bin("==",v829,"pwild") then
do return R.list("true",R.list()) end
end
if R.bin("==",v829,"pvar") then
local v833 = R.get(v825,R.num("1"))
local v834 = R.call(v510,v827,v833)
if R.bin("!=",v834,"") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v826),", "),v834),")"),R.list()) end
end
R.call(P["push_back"],v827,R.list(v833,v826))
do return R.list("true",R.list(R.bin("+",R.bin("+",R.bin("+","local v_",R.call(v483,v833))," = "),v826))) end
end
if R.bin("==",v829,"plit") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v826),", "),R.call(v503,R.get(v825,R.num("1")),v828)),")"),R.list()) end
end
if R.bin("==",v829,"pprefix") then
local v835 = R.call(v503,R.get(v825,R.num("1")),v828)
local v836 = R.call(v513,R.get(v825,R.num("2")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternAfter(",v826),", "),v835),")"),v827,v828)
local v837 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternPrefix(",v826),", "),v835),")")
if R.bin("!=",R.get(v836,R.num("0")),"true") then
v837 = R.assign(v837,R.bin("+",R.bin("+",v837," and "),R.get(v836,R.num("0"))))
end
do return R.list(v837,R.get(v836,R.num("1"))) end
end
if R.bin("==",v829,"plist") then
local v838 = R.get(v825,R.num("1"))
local v839 = R.get(v825,R.num("2"))
local v840 = R.list()
local v841 = R.list()
if R.bin(">",R.call(P["len"],v839),R.num("0")) then
R.call(P["push_back"],v840,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternList(",v826),", "),R.call(R["str"],R.call(P["len"],v838))),")"))
else
R.call(P["push_back"],v840,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v826),", "),R.call(v495,"List")),", "),R.call(R["str"],R.call(P["len"],v838))),")"))
end
R.call(P["push_back"],v840,R.bin("+",R.bin("+","R.patternShape(",v826),", false)"))
local v842 = R.num("0")
for v843 in R.iter(v838) do
if true then
local v844 = v843

local v845 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v826),", "),R.call(R["str"],v842)),")")
local v846 = R.call(v513,v844,v845,v827,v828)
if R.bin("!=",R.get(v846,R.num("0")),"true") then
R.call(P["push_back"],v840,R.get(v846,R.num("0")))
end
for v847 in R.iter(R.get(v846,R.num("1"))) do
if true then
local v848 = v847

R.call(P["push_back"],v841,v848)
end end
v842 = R.assign(v842,R.bin("+",v842,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v839),R.num("0")) then
local v849 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternRest(",v826),", "),R.call(R["str"],R.call(P["len"],v838))),")")
local v850 = R.call(v513,R.get(v839,R.num("0")),v849,v827,v828)
if R.bin("!=",R.get(v850,R.num("0")),"true") then
R.call(P["push_back"],v840,R.get(v850,R.num("0")))
end
for v851 in R.iter(R.get(v850,R.num("1"))) do
if true then
local v852 = v851

R.call(P["push_back"],v841,v852)
end end
end
do return R.list(R.call(P["join"],v840," and "),v841) end
end
if (R.bin("==",v829,"ptag") or R.bin("==",v829,"ptuple")) then
local v853 = "Tuple"
local v854 = false
if R.bin("==",v829,"ptag") then
v853 = R.assign(v853,R.get(v825,R.num("1")))
v854 = R.assign(v854,true)
end
local v855 = R.get(v825,R.num("1"))
if R.bin("==",v829,"ptag") then
v855 = R.assign(v855,R.get(v825,R.num("2")))
end
local v856 = R.list()
local v857 = R.list()
R.call(P["push_back"],v856,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v826),", "),R.call(v495,v853)),", "),R.call(R["str"],R.call(P["len"],v855))),")"))
if v854 then
R.call(P["push_back"],v856,R.bin("+",R.bin("+","R.patternShape(",v826),", true)"))
else
R.call(P["push_back"],v856,R.bin("+",R.bin("+","R.patternShape(",v826),", false)"))
end
local v858 = R.num("0")
for v859 in R.iter(v855) do
if true then
local v860 = v859

local v861 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v826),", "),R.call(R["str"],v858)),")")
local v862 = R.call(v513,v860,v861,v827,v828)
if R.bin("!=",R.get(v862,R.num("0")),"true") then
R.call(P["push_back"],v856,R.get(v862,R.num("0")))
end
for v863 in R.iter(R.get(v862,R.num("1"))) do
if true then
local v864 = v863

R.call(P["push_back"],v857,v864)
end end
v858 = R.assign(v858,R.bin("+",v858,R.num("1")))
end end
do return R.list(R.call(P["join"],v856," and "),v857) end
end
if R.bin("==",v829,"pmap") then
local v865 = R.get(v825,R.num("1"))
local v866 = R.get(v825,R.num("2"))
local v867 = R.get(v825,R.num("3"))
local v868 = R.list()
local v869 = R.list()
R.call(P["push_back"],v868,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternMap(",v826),", "),R.call(v495,v865)),")"))
local v870 = R.num("0")
while R.bin("<",v870,R.call(P["len"],v866)) do
local v871 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v826),", "),R.call(v503,R.get(v866,v870),v828)),")")
R.call(P["push_back"],v868,R.bin("+",v871," ~= nil"))
local v872 = R.call(v513,R.get(v867,v870),v871,v827,v828)
if R.bin("!=",R.get(v872,R.num("0")),"true") then
R.call(P["push_back"],v868,R.get(v872,R.num("0")))
end
for v873 in R.iter(R.get(v872,R.num("1"))) do
if true then
local v874 = v873

R.call(P["push_back"],v869,v874)
end end
v870 = R.assign(v870,R.bin("+",v870,R.num("1")))
end
do return R.list(R.call(P["join"],v868," and "),v869) end
end
do return R.list("true",R.list()) end

end
return R.None
end end
error("no matching clause for pat_code") end)
v471["pat_code"] = v513
v514 = R.fn("cg_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","clause","level","ctx"},false,false) then
local v875 = R.patternArg(A,K,0,"lines")
local v876 = R.patternArg(A,K,1,"clause")
local v877 = R.patternArg(A,K,2,"level")
local v878 = R.patternArg(A,K,3,"ctx")

do
local v879 = R.get(v876,R.num("0"))
local v880 = R.get(v876,R.num("2"))
local v881 = R.get(v876,R.num("3"))
local v882 = R.list()
for v883 in R.iter(v879) do
if true then
local v884 = v883

R.call(P["push_back"],v882,R.call(v512,v884))
end end
local v885 = R.bin("+",R.bin("+","{",R.call(P["join"],v882,", ")),"}")
local v886 = R.list()
local v887 = R.list()
local v888 = R.list()
R.call(P["push_back"],v886,R.bin("+",R.bin("+","R.patternArgs(A,K,",v885),",false,false)"))
local v889 = R.num("0")
for v890 in R.iter(v879) do
if true then
local v891 = v890

local v892 = R.call(v512,v891)
local v893 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v889)),", "),v892),")")
local v894 = R.call(v513,v891,v893,v888,v878)
if R.bin("!=",R.get(v894,R.num("0")),"true") then
R.call(P["push_back"],v886,R.get(v894,R.num("0")))
end
for v895 in R.iter(R.get(v894,R.num("1"))) do
if true then
local v896 = v895

R.call(P["push_back"],v887,v896)
end end
v889 = R.assign(v889,R.bin("+",v889,R.num("1")))
end end
local v897 = R.call(v499,v877)
local v898 = R.call(v499,R.bin("+",v877,R.num("1")))
local v899 = R.call(v499,R.bin("+",v877,R.num("2")))
R.call(P["push_back"],v875,R.bin("+",v897,"do"))
R.call(P["push_back"],v875,R.bin("+",v898,"local G={}"))
R.call(P["push_back"],v875,R.bin("+",R.bin("+",R.bin("+",v898,"if "),R.call(P["join"],v886," and "))," then"))
for v900 in R.iter(v887) do
if true then
local v901 = v900

R.call(P["push_back"],v875,R.bin("+",v899,v901))
end end
if R.bin(">",R.call(P["len"],v880),R.num("0")) then
R.call(P["push_back"],v875,R.bin("+",R.bin("+",R.bin("+",v899,"if "),R.call(v503,R.get(v880,R.num("0")),v878))," then"))
R.call(v504,v875,v881,R.bin("+",v877,R.num("3")),v878)
R.call(P["push_back"],v875,R.bin("+",R.call(v499,R.bin("+",v877,R.num("3"))),"do return R.None end"))
R.call(P["push_back"],v875,R.bin("+",v899,"end"))
else
R.call(v504,v875,v881,R.bin("+",v877,R.num("2")),v878)
R.call(P["push_back"],v875,R.bin("+",v899,"do return R.None end"))
end
R.call(P["push_back"],v875,R.bin("+",v898,"end"))
R.call(P["push_back"],v875,R.bin("+",v897,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_clause") end)
v471["cg_clause"] = v514
v515 = R.fn("cg_wrappers",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","name","clause","level","ctx"},false,false) then
local v902 = R.patternArg(A,K,0,"lines")
local v903 = R.patternArg(A,K,1,"name")
local v904 = R.patternArg(A,K,2,"clause")
local v905 = R.patternArg(A,K,3,"level")
local v906 = R.patternArg(A,K,4,"ctx")

do
local v907 = R.get(v904,R.num("0"))
local v908 = R.get(v904,R.num("1"))
local v909 = R.call(P["len"],v907)
local v910 = R.neg(R.num("1"))
local v911 = R.num("0")
while R.bin("<",v911,v909) do
if (R.bin(">",R.call(P["len"],R.get(v908,v911)),R.num("0")) and R.bin("<",v910,R.num("0"))) then
v910 = R.assign(v910,v911)
end
v911 = R.assign(v911,R.bin("+",v911,R.num("1")))
end
if R.bin("<",v910,R.num("0")) then
do return R["None"] end
end
local v912 = v910
while R.bin("<",v912,v909) do
local v913 = R.list()
local v914 = R.num("0")
while R.bin("<",v914,v912) do
R.call(P["push_back"],v913,R.call(v512,R.get(v907,v914)))
v914 = R.assign(v914,R.bin("+",v914,R.num("1")))
end
local v915 = R.bin("+",R.bin("+","{",R.call(P["join"],v913,", ")),"}")
local v916 = R.list()
local v917 = R.list()
local v918 = R.list()
R.call(P["push_back"],v916,R.bin("+",R.bin("+","R.patternArgs(A,K,",v915),",false,false)"))
v914 = R.assign(v914,R.num("0"))
while R.bin("<",v914,v912) do
local v919 = R.call(v512,R.get(v907,v914))
local v920 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v914)),", "),v919),")")
local v921 = R.call(v513,R.get(v907,v914),v920,v918,v906)
if R.bin("!=",R.get(v921,R.num("0")),"true") then
R.call(P["push_back"],v916,R.get(v921,R.num("0")))
end
for v922 in R.iter(R.get(v921,R.num("1"))) do
if true then
local v923 = v922

R.call(P["push_back"],v917,v923)
end end
v914 = R.assign(v914,R.bin("+",v914,R.num("1")))
end
local v924 = R.call(v499,v905)
local v925 = R.call(v499,R.bin("+",v905,R.num("1")))
local v926 = R.call(v499,R.bin("+",v905,R.num("2")))
R.call(P["push_back"],v902,R.bin("+",v924,"do"))
R.call(P["push_back"],v902,R.bin("+",v925,"local G={}"))
R.call(P["push_back"],v902,R.bin("+",R.bin("+",R.bin("+",v925,"if "),R.call(P["join"],v916," and "))," then"))
for v927 in R.iter(v917) do
if true then
local v928 = v927

R.call(P["push_back"],v902,R.bin("+",v926,v928))
end end
local v929 = R.list()
v914 = R.assign(v914,R.num("0"))
while R.bin("<",v914,v912) do
local v930 = R.call(v512,R.get(v907,v914))
R.call(P["push_back"],v929,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v914)),", "),v930),")"))
v914 = R.assign(v914,R.bin("+",v914,R.num("1")))
end
local v931 = v912
while R.bin("<",v931,v909) do
local v932 = R.call(v511,R.get(v907,v931))
if R.bin("!=",R.get(v932,R.num("0")),"pvar") then
R.call(v49["fail"],"default parameter must be a simple name")
end
local v933 = R.get(v932,R.num("1"))
local v934 = R.call(v503,R.get(R.get(v908,v931),R.num("0")),v906)
R.call(P["push_back"],v902,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v926,"local v_"),R.call(v483,v933))," = "),v934))
R.call(P["push_back"],v929,R.bin("+","v_",R.call(v483,v933)))
v931 = R.assign(v931,R.bin("+",v931,R.num("1")))
end
local v935 = R.bin("+","R.call(",v903)
if R.bin(">",R.call(P["len"],v929),R.num("0")) then
v935 = R.assign(v935,R.bin("+",R.bin("+",v935,", "),R.call(P["join"],v929,", ")))
end
v935 = R.assign(v935,R.bin("+",v935,")"))
R.call(P["push_back"],v902,R.bin("+",R.bin("+",R.bin("+",v926,"do return "),v935)," end"))
R.call(P["push_back"],v902,R.bin("+",v925,"end"))
R.call(P["push_back"],v902,R.bin("+",v924,"end"))
v912 = R.assign(v912,R.bin("+",v912,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_wrappers") end)
v471["cg_wrappers"] = v515
v516 = R.fn("collect_aliases",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v936 = R.patternArg(A,K,0,"stmts")

do
local v937 = R.list()
for v938 in R.iter(v936) do
if true then
local v939 = v938

if R.bin("==",R.get(v939,R.num("0")),"typedef") then
R.call(P["push_back"],v937,R.list(R.get(v939,R.num("1")),R.get(v939,R.num("2")),R.call(v337["normalize_type_tokens"],R.get(v939,R.num("3")))))
end
end end
do return v937 end

end
return R.None
end end
error("no matching clause for collect_aliases") end)
v471["collect_aliases"] = v516
v517 = R.fn("clause_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","clause"},false,false) then
local v940 = R.patternArg(A,K,0,"ctx")
local v941 = R.patternArg(A,K,1,"clause")

do
local v942 = R.list()
for v943 in R.iter(R.get(v941,R.num("0"))) do
if true then
local v944 = v943

R.call(v478,v944,v942)
end end
for v945 in R.iter(R.get(v941,R.num("1"))) do
if true then
local v946 = v945

if R.bin(">",R.call(P["len"],v946),R.num("0")) then
R.call(v479,R.get(v946,R.num("0")),v942)
end
end end
R.call(v480,R.get(v941,R.num("3")),v942)
local v947 = R.call(v490,v940,v942)
if R.bin(">",R.call(P["len"],v941),R.num("5")) then
R.set(v947,R.num("7"),R.get(v941,R.num("5")))
else
R.set(v947,R.num("7"),R.list())
end
if R.bin(">",R.call(P["len"],v941),R.num("4")) then
R.set(v947,R.num("8"),R.get(v941,R.num("4")))
else
R.set(v947,R.num("8"),R.list())
end
do return v947 end

end
return R.None
end end
error("no matching clause for clause_ctx") end)
v471["clause_ctx"] = v517
v518 = R.fn("resolve_use_segments",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"segments","ctx"},false,false) then
local v948 = R.patternArg(A,K,0,"segments")
local v949 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v948),R.num("0")) then
do return R["None"] end
end
local v950 = R.get(R.get(v948,R.num("0")),R.num("1"))
local v951 = ""
if R.bin("==",v950,"FunTools") then
v951 = R.assign(v951,"R[\"FunTools\"]")
else
v951 = R.assign(v951,R.call(v485,v949,v950))
if R.bin("==",v951,"") then
R.call(v49["fail"],R.bin("+","unknown module ",v950))
end
end
if (R.bin("==",R.call(P["len"],v948),R.num("1")) and R.bin("!=",v950,"FunTools")) then
do return R["None"] end
end
local v952 = R.num("1")
while R.bin("<",v952,R.call(P["len"],v948)) do
local v953 = R.get(v948,v952)
local v954 = R.get(v953,R.num("0"))
if R.bin("==",v954,"name") then
if R.bin("==",v952,R.bin("-",R.call(P["len"],v948),R.num("1"))) then
R.call(v486,v949,R.get(v953,R.num("1")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v951),", "),R.call(v495,R.get(v953,R.num("1")))),")"))
else
v951 = R.assign(v951,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v951),", "),R.call(v495,R.get(v953,R.num("1")))),")"))
end
elseif R.bin("==",v954,"group") then
for v955 in R.iter(R.get(v953,R.num("1"))) do
if true then
local v956 = v955

R.call(v486,v949,v956,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v951),", "),R.call(v495,v956)),")"))
end end
elseif R.bin("==",v954,"all") then
R.call(v49["fail"],R.bin("+","use ... is not supported for module ",v950))
end
v952 = R.assign(v952,R.bin("+",v952,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_use_segments") end)
v471["resolve_use_segments"] = v518
v519 = R.fn("cg_module_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","table_var","body","level","ctx"},false,false) then
local v957 = R.patternArg(A,K,0,"lines")
local v958 = R.patternArg(A,K,1,"table_var")
local v959 = R.patternArg(A,K,2,"body")
local v960 = R.patternArg(A,K,3,"level")
local v961 = R.patternArg(A,K,4,"ctx")

do
local v962 = R.call(v499,v960)
local v963 = R.list()
for v964 in R.iter(v959) do
if true then
local v965 = v964

if R.bin("==",R.get(v965,R.num("0")),"fun") then
local v966 = R.call(v489,v961,"fn")
R.call(v486,v961,R.get(v965,R.num("1")),v966)
R.call(P["push_back"],v963,R.bin("+","local ",v966))
elseif R.bin("==",R.get(v965,R.num("0")),"mod") then
local v967 = R.call(v489,v961,"mod")
R.call(v486,v961,R.get(v965,R.num("1")),v967)
R.call(v488,v961,R.get(v965,R.num("1")),v967)
R.call(P["push_back"],v963,R.bin("+","local ",v967))
end
end end
local v968 = R.call(v481,R.call(v482,v961,R.num("9")))
for v969 in R.iter(R.call(v516,v959)) do
if true then
local v970 = v969

R.call(P["push_back"],v968,v970)
end end
R.set(v961,R.num("9"),v968)
for v971 in R.iter(v959) do
if true then
local v972 = v971

if R.bin("==",R.get(v972,R.num("0")),"use") then
R.call(v518,R.get(v972,R.num("1")),v961)
end
end end
for v973 in R.iter(v963) do
if true then
local v974 = v973

R.call(P["push_back"],v957,R.bin("+",v962,v974))
end end
for v975 in R.iter(v959) do
if true then
local v976 = v975

local v977 = R.get(v976,R.num("0"))
if R.bin("==",v977,"fun") then
local v978 = R.call(v485,v961,R.get(v976,R.num("1")))
R.call(v520,v957,v976,v978,v961)
if (not R.call(v484,R.get(v976,R.num("1")))) then
R.call(P["push_back"],v957,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v962,v958),"["),R.call(v495,R.get(v976,R.num("1")))),"] = "),v978))
end
elseif R.bin("==",v977,"mod") then
R.call(v505,v957,v976,v960,v961)
local v979 = R.call(v485,v961,R.get(v976,R.num("1")))
if (not R.call(v484,R.get(v976,R.num("1")))) then
R.call(P["push_back"],v957,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v962,v958),"["),R.call(v495,R.get(v976,R.num("1")))),"] = "),v979))
end
elseif (R.bin("==",v977,"use") or R.bin("==",v977,"typedef")) then
do local unused = R["None"] end
elseif (R.bin("==",v977,"decl") or R.bin("==",v977,"decl_typed")) then
R.call(v505,v957,v976,v960,v961)
if (not R.call(v484,R.get(v976,R.num("1")))) then
R.call(P["push_back"],v957,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v962,v958),"["),R.call(v495,R.get(v976,R.num("1")))),"] = v_"),R.call(v483,R.get(v976,R.num("1")))))
end
elseif R.bin("==",v977,"assign") then
R.call(v505,v957,v976,v960,v961)
if (R.bin("==",R.get(R.get(v976,R.num("1")),R.num("0")),"var") and (not R.call(v484,R.get(R.get(v976,R.num("1")),R.num("1"))))) then
R.call(P["push_back"],v957,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v962,v958),"["),R.call(v495,R.get(R.get(v976,R.num("1")),R.num("1")))),"] = v_"),R.call(v483,R.get(R.get(v976,R.num("1")),R.num("1")))))
end
else
R.call(v505,v957,v976,v960,v961)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_module_body") end)
v471["cg_module_body"] = v519
v520 = R.fn("cg_fun_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","target","ctx"},false,false) then
local v980 = R.patternArg(A,K,0,"lines")
local v981 = R.patternArg(A,K,1,"node")
local v982 = R.patternArg(A,K,2,"target")
local v983 = R.patternArg(A,K,3,"ctx")

do
local v984 = R.get(v981,R.num("1"))
local v985 = R.get(v981,R.num("2"))
local v986 = v982
R.call(P["push_back"],v980,R.bin("+",R.bin("+",R.bin("+",v986," = R.fn("),R.call(v495,v984)),", function(...) local A,K=R.args(...)"))
for v987 in R.iter(v985) do
if true then
local v988 = v987

local v989 = R.call(v517,v983,v988)
R.call(v514,v980,v988,R.num("1"),v989)
end end
for v990 in R.iter(v985) do
if true then
local v991 = v990

local v992 = R.call(v517,v983,v991)
R.call(v515,v980,v986,v991,R.num("1"),v992)
end end
R.call(P["push_back"],v980,R.bin("+",R.bin("+","    error(",R.call(v495,R.bin("+","no matching clause for ",v984))),")"))
R.call(P["push_back"],v980,"end)")
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun_target") end)
v471["cg_fun_target"] = v520
v521 = R.fn("cg_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","prefix","ctx"},false,false) then
local v993 = R.patternArg(A,K,0,"lines")
local v994 = R.patternArg(A,K,1,"node")
local v995 = R.patternArg(A,K,2,"prefix")
local v996 = R.patternArg(A,K,3,"ctx")

do
R.call(v520,v993,v994,R.bin("+",v995,R.get(v994,R.num("1"))),v996)
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun") end)
v471["cg_fun"] = v521
v522 = R.fn("gen_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","ctx"},false,false) then
local v997 = R.patternArg(A,K,0,"stmts")
local v998 = R.patternArg(A,K,1,"ctx")

do
R.set(v998,R.num("0"),R.list())
for v999 in R.iter(v997) do
if true then
local v1000 = v999

if R.bin("==",R.get(v1000,R.num("0")),"fun") then
R.call(P["push_back"],R.get(v998,R.num("0")),R.get(v1000,R.num("1")))
end
end end
R.set(v998,R.num("4"),R.list())
R.set(v998,R.num("5"),R.list())
R.set(v998,R.num("7"),R.list())
R.set(v998,R.num("8"),R.list())
R.set(v998,R.num("9"),R.list())
local v1001 = R.list()
local v1002 = R.list()
for v1003 in R.iter(R.get(v998,R.num("3"))) do
if true then
local v1004 = v1003

R.call(P["push_back"],v1002,R.list("mod",R.get(v1004,R.num("0")),R.get(v1004,R.num("1"))))
local v1005 = R.call(v489,v998,"mod")
R.call(v488,v998,R.get(v1004,R.num("0")),v1005)
R.call(v486,v998,R.get(v1004,R.num("0")),v1005)
R.call(P["push_back"],v1001,R.bin("+","local ",v1005))
end end
for v1006 in R.iter(v1002) do
if true then
local v1007 = v1006

R.call(v505,v1001,v1007,R.num("0"),v998)
end end
local v1008 = R.list()
for v1009 in R.iter(v997) do
if true then
local v1010 = v1009

if (R.bin("==",R.get(v1010,R.num("0")),"decl") or R.bin("==",R.get(v1010,R.num("0")),"decl_typed")) then
R.call(v477,v1008,R.get(v1010,R.num("1")))
elseif R.bin("==",R.get(v1010,R.num("0")),"destructure") then
R.call(v478,R.get(v1010,R.num("1")),v1008)
end
end end
for v1011 in R.iter(v1008) do
if true then
local v1012 = v1011

R.call(P["push_back"],v1001,R.bin("+","local v_",R.call(v483,v1012)))
end end
for v1013 in R.iter(v997) do
if true then
local v1014 = v1013

if (R.bin("==",R.get(v1014,R.num("0")),"mod") and R.bin("==",R.call(v487,v998,R.get(v1014,R.num("1"))),"")) then
local v1015 = R.call(v489,v998,"mod")
R.call(v488,v998,R.get(v1014,R.num("1")),v1015)
R.call(v486,v998,R.get(v1014,R.num("1")),v1015)
R.call(P["push_back"],v1001,R.bin("+","local ",v1015))
end
end end
R.set(v998,R.num("9"),R.call(v516,v997))
R.set(v998,R.num("5"),R.list())
R.call(v480,v997,R.get(v998,R.num("5")))
for v1016 in R.iter(v1008) do
if true then
local v1017 = v1016

R.call(v477,R.get(v998,R.num("5")),v1017)
end end
for v1018 in R.iter(v997) do
if true then
local v1019 = v1018

if R.bin("==",R.get(v1019,R.num("0")),"use") then
R.call(v518,R.get(v1019,R.num("1")),v998)
end
end end
for v1020 in R.iter(v997) do
if true then
local v1021 = v1020

if R.bin("==",R.get(v1021,R.num("0")),"fun") then
R.call(v521,v1001,v1021,"simp_",v998)
end
end end
for v1022 in R.iter(v997) do
if true then
local v1023 = v1022

if R.bin("!=",R.get(v1023,R.num("0")),"fun") then
R.call(v505,v1001,v1023,R.num("0"),v998)
end
end end
do return R.call(P["join"],v1001,"\n") end

end
return R.None
end end
error("no matching clause for gen_program") end)
v471["gen_program"] = v522
local v1024 = {__module=true}
local v1025
v1025 = R.fn("runtime_bundle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","local R = {}\ndo\nlocal unpack = table.unpack or unpack\nlocal function pack(...) return {n = select('#', ...), ...} end\nlocal atoms = {}\nfunction R.atom(name)\n    if not atoms[name] then atoms[name] = {kind='Atom', name=name} end\n    return atoms[name]\nend\nfunction R.list(...) return {kind='List', ...} end\nfunction R.tuple(...) return {kind='Tuple', ...} end\nR.None = {kind='None', tag=true}\nfunction R.tag(name, ...)\n    if name == 'None' and select('#', ...) == 0 then return R.None end\n    return {kind=name, tag=true, ...}\nend\nfunction R.Ok(...) return R.tag('Ok', ...) end\nfunction R.Err(...) return R.tag('Err', ...) end\nfunction R.Some(...) return R.tag('Some', ...) end\n\n-- Numeric hooks are installed by the next chunk, not at runtime initialization.\nlocal function numeric(v) return R.numeric and R.numeric(v) or type(v)=='number' end\nlocal function less(a,b)\n    if R.compare and numeric(a) and numeric(b) then return R.compare(a,b)<0 end\n    return a<b\nend\nlocal function add(a,b)\n    if R.arith and numeric(a) and numeric(b) then return R.arith('+',a,b) end\n    return a+b\nend\nlocal function key(k)\n    if numeric(k) then return 'n' .. (R.numberKey and R.numberKey(k) or tostring(k)) end\n    if type(k)=='string' then return 's' .. k end\n    return k\nend\nlocal function index(i)\n    if type(i) ~= 'number' and numeric(i) then i = tonumber(R.numberKey(i)) end\n    assert(type(i)=='number' and i >= 0 and i % 1 == 0, 'expected nonnegative integer index')\n    return i\nend\n-- Keep index arithmetic separate: clx otherwise evaluates it for nonnumeric map keys.\nfunction R.offset(k) return index(k)+1 end\nfunction R.map(name, flat)\n    if type(name) ~= 'string' then return R.transform(name, flat) end\n    local m = {kind=name=='' and 'Map' or name, entries={}, order={}}\n    assert(#flat % 2 == 0, 'expected key/value pairs')\n    for i=1,#flat,2 do R.set(m, flat[i], flat[i+1]) end\n    return m\nend\nfunction R.get(o, k)\n    if type(o)=='string' then\n        local i = R.offset(k)\n        if i <= #o then return o:sub(i,i) end\n        return nil\n    end\n    if o.entries then\n        local e = o.entries[key(k)]\n        if e then return e.value end\n        return nil\n    end\n    if numeric(k) then return o[R.offset(k)] end\n    return o[k]\nend\nfunction R.set(o, k, v)\n    assert(v ~= nil, 'use None instead of nil')\n    if o.entries then\n        local id = key(k)\n        local e = o.entries[id]\n        if not e then\n            e = {key=k}\n            o.entries[id], o.order[#o.order+1] = e, e\n        end\n        e.value = v\n    else\n        local i = R.offset(k)\n        assert(o.kind=='List' and i <= #o, 'invalid list assignment')\n        o[i] = v\n    end\n    return v\nend\nfunction R.len(o) return type(o)=='table' and o.order and #o.order or #o end\nR.size = R.len\nfunction R.empty(o) return R.len(o)==0 end\nfunction R.is(o, kind, n)\n    return type(o)=='table' and o.kind==kind and (n==nil or R.len(o)==n)\nend\nlocal function equal(a,b,seen)\n    if rawequal(a,b) then return true end\n    if numeric(a) or numeric(b) then return numeric(a) and numeric(b) and key(a)==key(b) end\n    if type(a)~='table' or type(b)~='table' or not a.kind or a.kind~=b.kind then return false end\n    if a.tag~=b.tag or (not a.entries)~=(not b.entries) then return false end\n    if not (a.entries or a.tag or a.kind=='List' or a.kind=='Tuple') then return false end\n    if R.len(a)~=R.len(b) then return false end\n    if seen[a] and seen[a][b] then return true end\n    seen[a] = seen[a] or {}\n    seen[a][b] = true\n    if a.entries then\n        for id,e in pairs(a.entries) do\n            if not b.entries[id] or not equal(e.value,b.entries[id].value,seen) then return false end\n        end\n    else\n        for i=1,#a do if not equal(a[i],b[i],seen) then return false end end\n    end\n    return true\nend\nfunction R.eq(a,b) return equal(a,b,{}) end\nlocal function render(v,active)\n    if numeric(v) then return R.numberKey(v) end\n    if type(v)~='table' or not v.kind then return tostring(v) end\n    if active[v] then return '...' end\n    active[v] = true\n    local parts, left, right = {}, '(', ')'\n    if v.entries then\n        left, right = (v.kind=='Map' and '' or v.kind)..'{', '}'\n        for i,e in ipairs(v.order) do parts[i]=render(e.key,active)..': '..render(e.value,active) end\n    else\n        if v.tag then\n            left = v.kind..'('\n            if #v==0 then left,right=v.kind,'' end\n        elseif v.kind=='List' then left,right='[',']'\n        elseif v.kind=='Atom' then left,right='@'..v.name,''\n        elseif v.kind~='Tuple' then left,right='<'..v.kind..'>','' end\n        for i=1,#v do parts[i]=render(v[i],active) end\n    end\n    active[v]=nil\n    return left..table.concat(parts,', ')..right\nend\nfunction R.str(v) return render(v,{}) end\nfunction R.print(...)\n    local out = {}\n    for i=1,select('#',...) do out[i]=R.str(select(i,...)) end\n    print(table.concat(out,' '))\nend\n\nlocal tasks,current={},nil\nfunction R.generator(fn)\n    -- Capture a stable frame, not a parameter slot reused by clx on suspension.\n    local state={fn=fn}\n    local co = coroutine.create(function() state.fn(coroutine.yield) end)\n    return {kind='Generator', nextValue=function()\n        if coroutine.status(co)=='dead' then return nil end\n        while true do\n            local ok,v = coroutine.resume(co)\n            if not ok then error(v,0) end\n            if coroutine.status(co)=='dead' then return nil end\n            if not (current and current.wait) then return v end\n            -- Forward scheduler suspension through nested generator frames.\n            coroutine.yield()\n        end\n    end}\nend\nfunction R.iter(o)\n    if type(o)=='function' then return o end\n    if type(o)=='string' then return o:gmatch('.') end\n    if o.nextValue then return o.nextValue end\n    local i=0\n    return function()\n        i=i+1\n        if o.entries then\n            local e=o.order[i]\n            if e then return R.tuple(e.key,e.value) end\n            return nil\n        end\n        return o[i]\n    end\nend\nfunction R.enumerate(o,start)\n    return R.generator(function(emit)\n        local i=start or 0\n        for x in R.iter(o) do emit(R.tuple(i,x)); i=i+1 end\n    end)\nend\nfunction R.range(first,last,step)\n    if last==nil then first,last=0,first end\n    step=step or 1\n    assert(not R.eq(step,0),'zero range step')\n    return R.generator(function(emit)\n        local i, up=first,less(0,step)\n        while (up and less(i,last)) or (not up and less(last,i)) do\n            emit(i)\n            i=add(i,step)\n        end\n    end)\nend\nfunction R.collect(o)\n    local a=R.list()\n    for x in R.iter(o) do a[#a+1]=x end\n    return a\nend\nfunction R.transform(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then return R.Some(f(o[1])) end\n    if R.is(o,'Ok',1) then return R.Ok(f(o[1])) end\n    if R.is(o,'Err',1) then return o end\n    local a=R.list()\n    for x in R.iter(o) do R.push_back(a,f(x)) end\n    return a\nend\nfunction R.filter(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then if f(o[1]) then return o end return R.None end\n    local a=R.list()\n    for x in R.iter(o) do if f(x) then a[#a+1]=x end end\n    return a\nend\nfunction R.reduce(o,f,init)\n    local acc=init\n    for x in R.iter(o) do\n        if acc==nil then acc=x else acc=f(acc,x) end\n    end\n    return acc\nend\nfunction R.fold(o,init,f) return R.reduce(o,f,init) end\nfunction R.for_each(o,f) for x in R.iter(o) do f(x) end end\nR.foreach=R.for_each\nfunction R.any(o,f) for x in R.iter(o) do if f(x) then return true end end return false end\nfunction R.all(o,f) for x in R.iter(o) do if not f(x) then return false end end return true end\nfunction R.sum(o) return R.reduce(o,add,0) end\nfunction R.zip(a,b)\n    if a==R.None or R.is(a,'Some',1) or b==R.None or R.is(b,'Some',1) then\n        if R.is(a,'Some',1) and R.is(b,'Some',1) then return R.Some(R.tuple(a[1],b[1])) end\n        return R.None\n    end\n    local nextB=R.iter(b)\n    local out=R.list()\n    for x in R.iter(a) do\n        local y=nextB()\n        if y==nil then break end\n        out[#out+1]=R.tuple(x,y)\n    end\n    return out\nend\nfunction R.keys(m) return R.transform(m,function(p) return p[1] end) end\nfunction R.values(m) return R.transform(m,function(p) return p[2] end) end\n\n-- Vector capacity is a logical high-water mark; Lua manages physical storage.\nlocal function bound(a,i)\n    i=index(i)\n    assert(i<=#a,'index out of bounds')\n    return i\nend\nfunction R.at(a,i)\n    local v=R.get(a,i)\n    assert(v~=nil,'index out of bounds')\n    return v\nend\nfunction R.front(a) return R.at(a,0) end\nfunction R.back(a) return R.at(a,#a-1) end\nfunction R.capacity(a) return math.max(#a,a.cap or 0) end\nfunction R.reserve(a,n) a.cap=math.max(R.capacity(a),index(n)); return a end\nfunction R.shrink_to_fit(a) a.cap=#a; return a end\nfunction R.insert(a,i,v)\n    assert(v~=nil,'cannot insert nil')\n    table.insert(a,bound(a,i)+1,v)\n    return a\nend\nfunction R.push_back(a,v) return R.insert(a,#a,v) end\nfunction R.push_front(a,v) return R.insert(a,0,v) end\nR.push,R.append,R.emplace_back=R.push_back,R.push_back,R.push_back\nfunction R.remove(a,i)\n    R.reserve(a,#a)\n    R.at(a,i)\n    return table.remove(a,index(i)+1)\nend\nfunction R.pop_back(a) return R.remove(a,#a-1) end\nfunction R.pop_front(a) return R.remove(a,0) end\nR.pop=R.pop_back\nfunction R.erase(a,i,j)\n    if a.entries then\n        local id=key(i)\n        for p,e in ipairs(a.order) do\n            if e==a.entries[id] then table.remove(a.order,p); a.entries[id]=nil; break end\n        end\n        return a\n    end\n    i=bound(a,i)\n    j=bound(a,j or i+1)\n    assert(j>=i,'reversed erase range')\n    R.reserve(a,#a)\n    for p=i+1,#a do a[p]=a[p+j-i] end\n    return a\nend\nfunction R.clear(a)\n    if a.entries then a.entries,a.order={},{}; return a end\n    return R.erase(a,0,#a)\nend\nfunction R.resize(a,n,v)\n    n=index(n)\n    if n<#a then return R.erase(a,n,#a) end\n    if v==nil then v=R.None end\n    for i=#a+1,n do a[i]=v end\n    return a\nend\nfunction R.extend(a,b)\n    if a==b then b=R.collect(b) end\n    for x in R.iter(b) do a[#a+1]=x end\n    return a\nend\nfunction R.assign(a,b,v)\n    if a==b then return a end\n    R.clear(a)\n    if numeric(b) then return R.resize(a,b,v) end\n    return R.extend(a,b)\nend\nfunction R.slice(a,i,j)\n    if type(a)=='string' then\n        local n=#a\n        i=index(i or 0); j=index(j or n)\n        assert(j<=n,'string slice out of bounds')\n        assert(j>=i,'reversed string slice range')\n        return a:sub(i+1,j)\n    end\n    local out=R.list()\n    for p=bound(a,i or 0)+1,bound(a,j or #a) do out[#out+1]=a[p] end\n    return out\nend\nfunction R.swap(a,i,j)\n    if j==nil then\n        local tmp=R.collect(a)\n        R.assign(a,i); R.assign(i,tmp)\n    else\n        local x,y=R.at(a,i),R.at(a,j)\n        R.set(a,i,y); R.set(a,j,x)\n    end\n    return a\nend\nfunction R.reverse(a)\n    for i=1,math.floor(#a/2) do local j=#a-i+1; a[i],a[j]=a[j],a[i] end\n    return a\nend\nfunction R.sort(a,f)\n    if f then table.sort(a,function(x,y) return f(x,y) end) else table.sort(a,less) end\n    return a\nend\nfunction R.sorted(o,f) return R.sort(R.collect(o),f) end\nfunction R.find_if(o,f)\n    local i=0\n    for x in R.iter(o) do if f(x) then return i end; i=i+1 end\n    return -1\nend\nfunction R.find(o,v) return R.find_if(o,function(x) return R.eq(x,v) end) end\nfunction R.contains(o,v)\n    if type(o)=='string' then return type(v)=='string' and o:find(v,1,true)~=nil end\n    if type(o)=='table' and o.entries then return o.entries[key(v)]~=nil end\n    return R.find(o,v)~=-1\nend\nfunction R.count(o,v)\n    local n=0\n    for x in R.iter(o) do if R.eq(x,v) then n=n+1 end end\n    return n\nend\n\n-- FIFO queues with constant-time removal of losing select cases.\nlocal function push(q,node)\n    node.prev,node.owner=q.last,q\n    if q.last then q.last.next=node else q.first=node end\n    q.last=node\nend\nlocal function unlink(node)\n    local q=node.owner\n    if node.prev then node.prev.next=node.next else q.first=node.next end\n    if node.next then node.next.prev=node.prev else q.last=node.prev end\n    node.prev,node.next,node.owner=nil,nil,nil\nend\nlocal function cancel(w)\n    for _,node in ipairs(w) do unlink(node) end\nend\nlocal function register(w,q,i,v)\n    local node={waiter=w,i=i,value=v}\n    w[#w+1]=node\n    push(q,node)\nend\nlocal function wake(node,value,err)\n    local w=node.waiter\n    cancel(w)\n    w.i,w.value,w.err=node.i,value,err\n    if w.task then push(tasks,w.task) end\nend\nlocal function tick()\n    local t=tasks.first\n    unlink(t)\n    current=t\n    local result=pack(coroutine.resume(t.co))\n    current=nil\n    if coroutine.status(t.co)=='dead' then\n        t.result=result\n        while t.joiners.first do wake(t.joiners.first) end\n    elseif not t.wait then push(tasks,t) end\nend\nlocal function park(w)\n    if current then\n        -- Generator frames forward this suspension to the task coroutine.\n        current.wait=w\n        coroutine.yield()\n        current.wait=nil\n    else\n        while not w.i do\n            if not tasks.first then\n                cancel(w)\n                error('cooperative scheduler deadlock')\n            end\n            tick()\n        end\n    end\n    if w.err then error(w.err,0) end\n    return w.i,w.value\nend\nfunction R.spawn(fn,...)\n    local args=pack(...)\n    args.fn=fn\n    local t={kind='Task',joiners={},co=coroutine.create(function() return args.fn(unpack(args,1,args.n)) end)}\n    push(tasks,t)\n    return t\nend\nfunction R.join(t)\n    if not t.result then\n        local w={task=current}\n        register(w,t.joiners,1)\n        park(w)\n    end\n    local r=t.result\n    if not r[1] then error(r[2],0) end\n    return unpack(r,2,r.n)\nend\nfunction R.yield(...)\n    local co,main=coroutine.running()\n    if co and not main then return coroutine.yield(...) end\n    if tasks.first then tick() end\nend\nfunction R.channel(cap)\n    return {kind='Channel',limit=cap and index(cap) or math.huge,head=1,tail=0,queue={},send={},recv={}}\nend\nfunction R.chan(n) return R.channel(n or 0) end\nlocal function buffer(c,v)\n    c.tail=c.tail+1\n    c.queue[c.tail]=v\nend\nlocal function trySend(c,v)\n    assert(not c.closed,'closed channel')\n    if c.recv.first then wake(c.recv.first,v)\n    elseif c.tail-c.head+1<c.limit then buffer(c,v)\n    else return false end\n    return true\nend\nlocal function tryRecv(c)\n    local sender=c.send.first\n    if c.head<=c.tail then\n        local v=c.queue[c.head]\n        c.queue[c.head],c.head=nil,c.head+1\n        -- Reserve the freed slot before another sender can overtake this one.\n        if sender then buffer(c,sender.value); wake(sender) end\n        return true,v\n    end\n    if sender then wake(sender); return true,sender.value end\n    return c.closed,nil\nend\nfunction R.send(c,v)\n    assert(v~=nil,'cannot send nil')\n    if not trySend(c,v) then\n        local w={task=current}\n        register(w,c.send,1,v)\n        park(w)\n    end\nend\nfunction R.recv(c)\n    local ok,v=tryRecv(c)\n    if ok then return v end\n    local w={task=current}\n    register(w,c.recv,1)\n    local _,value=park(w)\n    return value\nend\nR.receive=R.recv\nfunction R.select(cases,hasDefault)\n    for _,case in ipairs(cases) do\n        assert(case[1]=='recv' or case[1]=='send','invalid select operation')\n        assert(case[2].kind=='Channel','expected channel')\n        assert(case[1]~='send' or case[3]~=nil,'cannot send nil')\n    end\n    -- Probe before registering so a select cannot rendezvous with itself.\n    for i,case in ipairs(cases) do\n        if case[1]=='recv' then\n            local ok,v=tryRecv(case[2])\n            if ok then return i,v end\n        elseif trySend(case[2],case[3]) then return i,nil end\n    end\n    if hasDefault then return 0,nil end\n    local w={task=current}\n    for i,case in ipairs(cases) do register(w,case[2][case[1]],i,case[3]) end\n    return park(w)\nend\nfunction R.close(c)\n    c.closed=true\n    while c.recv.first do wake(c.recv.first) end\n    while c.send.first do wake(c.send.first,nil,'closed channel') end\nend\n\nlocal ffi\nlocal function native()\n    if not ffi then\n        local ok,mod=pcall(require,'ffi')\n        assert(ok,'C interop requires LuaJIT ffi')\n        ffi=mod\n    end\n    return ffi\nend\nfunction R.cdef(decl) return native().cdef(decl) end\nfunction R.loadlib(name) return native().load(name) end\nfunction R.cstr(ptr) return native().string(ptr) end\n-- FFI returns 64-bit integers as cdata. Convert them to Simp numbers.\nfunction R.cvalue(v)\n    if type(v)~='cdata' then return v end\n    local s=tostring(v)\n    local digits=s:match('^(-?%d+)LL$') or s:match('^(-?%d+)ULL$')\n    if digits then return R.num(digits) end\n    return v\nend\n-- C takes machine numbers: convert arbitrary-precision values at the boundary.\nlocal function cplain(v)\n    if type(v)=='table' and R.numeric(v) then return tonumber(R.numberKey(v)) end\n    return v\nend\nfunction R.cargs(...)\n    local n=select('#',...)\n    local a={}\n    for i=1,n do a[i]=cplain((select(i,...))) end\n    return unpack(a,1,n)\nend\nR.C=setmetatable({}, {\n    __index=function(_,name) return function(...) return R.cvalue(native().C[name](R.cargs(...))) end end,\n    __call=function(_,name,...) return R.cvalue(native().C[name](R.cargs(...))) end\n})\nend\n\n-- Embedded after local R = {}. Magnitudes are unsigned decimal strings;\n-- scale counts fractional places. Keep native results short enough that\n-- LuaJIT's default tostring never rounds them or switches to exponent form.\ndo\n    local mt = {}\n    local function trim(s)\n        local i = s:find('[^0]')\n        return i and s:sub(i) or '0'\n    end\n\n    local function pad(s, n)\n        if s == '0' or n == 0 then return s end\n        return s .. string.rep('0', n)\n    end\n\n    local function make(sign, digits, scale)\n        digits = trim(digits)\n        if digits == '0' then return 0 end\n        if scale < 0 then\n            digits, scale = pad(digits, -scale), 0\n        elseif scale > 0 then\n            local last = #digits\n            while scale > 0 and digits:byte(last) == 48 do\n                last, scale = last - 1, scale - 1\n            end\n            digits = digits:sub(1, last)\n        end\n        if scale == 0 and #digits <= 14 then return sign * tonumber(digits) end\n        return setmetatable({sign = sign, digits = digits, scale = scale}, mt)\n    end\n\n    function R.num(s)\n        if type(s) ~= 'string' then error('expected numeric string') end\n        local body, exp = s:match('^([+-]?[%d.]+)[eE]([+-]?%d+)$')\n        local prefix, whole, frac = (body or s):match('^([+-]?)(%d*)%.?(%d*)$')\n        if not prefix or whole .. frac == '' then error('invalid number: ' .. s) end\n        exp = tonumber(exp or '0')\n        if exp < -1000000 or exp > 1000000 then error('decimal exponent out of range') end\n        return make(prefix == '-' and -1 or 1, whole .. frac, #frac - exp)\n    end\n\n    function R.numeric(v)\n        if type(v) == 'number' then return v > -math.huge and v < math.huge end\n        return type(v) == 'table' and getmetatable(v) == mt\n    end\n\n    local function parts(v)\n        if not R.numeric(v) then error('expected finite number') end\n        if type(v) == 'table' then return v.sign, v.digits, v.scale end\n        if v == 0 then return 1, '0', 0 end\n        if v % 1 ~= 0 then return parts(R.num(tostring(v))) end\n        local s = math.type and math.type(v) == 'integer' and tostring(v) or string.format('%.0f', v)\n        if v < 0 then return -1, s:sub(2), 0 end\n        return 1, s, 0\n    end\n\n    function R.numberKey(v)\n        local sign, d, k = parts(v)\n        if k >= #d then\n            d = '0.' .. string.rep('0', k - #d) .. d\n        elseif k > 0 then\n            d = d:sub(1, #d-k) .. '.' .. d:sub(#d-k+1)\n        end\n        return (sign < 0 and '-' or '') .. d\n    end\n\n    local function cmp(a, b)\n        if #a ~= #b then return #a < #b and -1 or 1 end\n        if a == b then return 0 end\n        return a < b and -1 or 1\n    end\n\n    local function align(a, i, b, j)\n        local k = math.max(i, j)\n        return pad(a, k-i), pad(b, k-j), k\n    end\n\n    function R.compare(x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if s ~= t then return s end\n        return s * cmp(align(a, i, b, j))\n    end\n\n    function R.neg(x)\n        local s, a, i = parts(x)\n        return make(-s, a, i)\n    end\n\n    -- Compute a + direction*b, with a >= b for subtraction.\n    local function combine(a, b, direction)\n        local out, carry = {}, 0\n        local n = math.max(#a, #b)\n        for p = 0, n-1 do\n            local x = p < #a and a:byte(#a-p)-48 or 0\n            local y = p < #b and b:byte(#b-p)-48 or 0\n            local z = x + direction*y + carry\n            out[n-p+1] = string.char(48 + z%10)\n            carry = math.floor(z/10)\n        end\n        out[1] = carry == 1 and '1' or ''\n        return trim(table.concat(out))\n    end\n\n    -- Base 10^6 keeps each multiply-accumulate below 2^53 on LuaJIT.\n    local function chunks(d)\n        local v = {}\n        for i = #d, 1, -6 do v[#v+1] = tonumber(d:sub(math.max(1, i-5), i)) end\n        return v\n    end\n\n    local function mul(a, b)\n        if a == '0' or b == '0' then return '0' end\n        local x, y, out = chunks(a), chunks(b), {}\n        for i = 1, #x do\n            local carry = 0\n            for j = 1, #y do\n                local p = i+j-1\n                local z = x[i]*y[j] + (out[p] or 0) + carry\n                out[p], carry = z%1000000, math.floor(z/1000000)\n            end\n            out[i+#y] = carry\n        end\n        local text = {}\n        for i = #out, 1, -1 do text[#text+1] = string.format('%06d', out[i]) end\n        return trim(table.concat(text))\n    end\n\n    local function divide(a, b, fractional)\n        if b == '0' then error('division by zero') end\n        local multiples = {[0] = '0', b}\n        for n = 2, 9 do multiples[n] = combine(multiples[n-1], b, 1) end\n        local rem, out = '0', {}\n        local function step(d)\n            rem = trim(rem .. d)\n            local n = 9\n            while cmp(rem, multiples[n]) < 0 do n = n-1 end\n            if n > 0 then rem = combine(rem, multiples[n], -1) end\n            out[#out+1] = string.char(48+n)\n        end\n        for p = 1, #a do step(a:sub(p,p)) end\n        local q = trim(table.concat(out))\n        if not fractional or rem == '0' then return q, rem, 0 end\n\n        -- A terminating reduced denominator divides 10^k for k <= log2(b).\n        -- Continue far enough to distinguish it from a repeating quotient.\n        local limit = math.max(4*#b, #b+34)\n        out = {}\n        while rem ~= '0' and #out < limit do step('0') end\n        local frac = table.concat(out)\n        if rem ~= '0' then\n            if #q > 34 then return pad(q:sub(1,34), #q-34), rem, 0 end\n            local places = q == '0' and frac:find('[^0]')+33 or 34-#q\n            frac = frac:sub(1, places)\n        end\n        return q .. frac, rem, #frac\n    end\n\n    local function power(x, sign, exponent, scale)\n        if scale ~= 0 then error('expected integer exponent') end\n        if exponent == '0' then return 1 end\n        if R.compare(x, 0) == 0 then\n            if sign < 0 then error('division by zero') end\n            return 0\n        end\n        if R.compare(x, 1) == 0 then return 1 end\n        if R.compare(x, -1) == 0 then return exponent:byte(-1)%2 == 0 and 1 or -1 end\n        local n = tonumber(exponent)\n        if n > 9007199254740991 then error('power exponent out of range') end\n        local result = 1\n        while n > 0 do\n            if n%2 == 1 then result = R.arith('*', result, x) end\n            n = math.floor(n/2)\n            if n > 0 then x = R.arith('*', x, x) end\n        end\n        if sign < 0 then return R.arith('/', 1, result) end\n        return result\n    end\n\n    function R.arith(op, x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if op == '*' then return make(s*t, mul(a,b), i+j) end\n        if op == '^' or op == '**' then return power(x, t, b, j) end\n        local k\n        a, b, k = align(a, i, b, j)\n        if op == '+' or op == '-' then\n            if op == '-' then t = -t end\n            if s == t then return make(s, combine(a,b,1), k) end\n            if cmp(a,b) < 0 then return make(t, combine(b,a,-1), k) end\n            return make(s, combine(a,b,-1), k)\n        end\n        if op == '/' or op == '//' or op == '%' then\n            local q, r, places = divide(a, b, op == '/')\n            if op == '/' then return make(s*t, q, places) end\n            if s ~= t and r ~= '0' then\n                q, r = combine(q,'1',1), combine(b,r,-1)\n            end\n            if op == '%' then return make(t, r, k) end\n            return make(s*t, q, 0)\n        end\n        error('unknown arithmetic operator: ' .. tostring(op))\n    end\n\n    function R.abs(x)\n        if R.compare(x,0) < 0 then return R.neg(x) end\n        return x\n    end\n    function R.min(x,y)\n        if R.compare(x,y) <= 0 then return x end\n        return y\n    end\n    function R.max(x,y)\n        if R.compare(x,y) >= 0 then return x end\n        return y\n    end\n    function R.clamp(x,lo,hi)\n        assert(R.compare(lo,hi) <= 0,'clamp bounds reversed')\n        if R.compare(x,lo) < 0 then return lo end\n        if R.compare(x,hi) > 0 then return hi end\n        return x\n    end\n    function R.floor(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s < 0 and -1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s < 0 and frac:find('[^0]') then return R.arith('-',v,1) end\n        return v\n    end\n    function R.ceil(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s > 0 and 1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s > 0 and frac:find('[^0]') then return R.arith('+',v,1) end\n        return v\n    end\n    function R.round(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        local whole = #a > k and a:sub(1,#a-k) or '0'\n        local frac = #a > k and a:sub(#a-k+1) or string.rep('0',k-#a)..a\n        local v = make(1,whole,0)\n        if frac:byte(1) >= 53 then v = R.arith('+',v,1) end\n        if s < 0 then return R.neg(v) end\n        return v\n    end\n    function R.gcd(a,b)\n        local _,_,ka = parts(a); local _,_,kb = parts(b)\n        assert(ka == 0 and kb == 0,'gcd expects integers')\n        local x,y = R.abs(a),R.abs(b)\n        while R.compare(y,0) ~= 0 do\n            local r = R.arith('%',x,y)\n            x,y = y,R.abs(r)\n        end\n        return x\n    end\n    function R.divmod(a,b)\n        return R.tuple(R.arith('//',a,b), R.arith('%',a,b))\n    end\n    function R.sqrt(x)\n        if R.compare(x,0) < 0 then error('sqrt of negative number') end\n        if R.compare(x,0) == 0 then return 0 end\n        local approx = tonumber(R.numberKey(x))\n        if not approx or approx == math.huge then error('number out of range for sqrt') end\n        local y = R.num(string.format('%.17g',math.sqrt(approx)))\n        for _=1,8 do y = R.arith('/',R.arith('+',y,R.arith('/',x,y)),2) end\n        return y\n    end\n    function R.pow(x,y) return R.arith('^',x,y) end\n    function R.parse_int(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?%d+$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.parse_decimal(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?[%d%.]+[eE]?[+-]?%d*$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.random() return math.random() end\n    function R.random_int(lo,hi)\n        local a,b = tonumber(R.numberKey(lo)),tonumber(R.numberKey(hi))\n        assert(a and b and a <= b,'invalid random range')\n        return math.random(a,b)\n    end\n    function R.random_seed(seed)\n        math.randomseed(tonumber(R.numberKey(seed)))\n        return R.None\n    end\n\n    mt.__tostring, mt.__unm = R.numberKey, R.neg\n    mt.__eq = function(a,b) return R.compare(a,b) == 0 end\n    mt.__lt = function(a,b) return R.compare(a,b) < 0 end\n    mt.__le = function(a,b) return R.compare(a,b) <= 0 end\n    for name, op in pairs({__add='+', __sub='-', __mul='*', __div='/', __idiv='//', __mod='%', __pow='^'}) do\n        mt[name] = function(a,b) return R.arith(op,a,b) end\n    end\nend\n\ndo\nlocal unpack = table.unpack or unpack\nlocal spread, kw, named = {}, {}, {}\nfunction R.spread(list) return setmetatable({list}, spread) end\nfunction R.kw(map) return setmetatable({map}, kw) end\nfunction R.named(name,value) return setmetatable({name,value}, named) end\n\nfunction R.args(...)\n    local a,k = R.list(), R.map('',{})\n    local function keyword(name,value)\n        assert(type(name)=='string', 'expected string keyword')\n        assert(R.get(k,name)==nil, 'duplicate keyword: '..name)\n        R.set(k,name,value)\n    end\n    for i=1,select('#',...) do\n        local v = select(i,...)\n        local marker = getmetatable(v)\n        if marker==spread then\n            assert(R.is(v[1],'List') or R.is(v[1],'Tuple'), 'expected list to spread')\n            for _,x in ipairs(v[1]) do a[#a+1]=x end\n        elseif marker==kw then\n            assert(type(v[1])=='table' and v[1].entries, 'expected keyword map')\n            for _,e in ipairs(v[1].order) do keyword(e.key,e.value) end\n        elseif marker==named then\n            keyword(v[1],v[2])\n        else\n            assert(v~=nil, 'use None instead of nil')\n            a[#a+1]=v\n        end\n    end\n    return a,k\nend\n\n-- Keep keywords marked so forwarding through a vararg wrapper is lossless.\nfunction R.call(fn,...)\n    for i=1,select('#',...) do\n        local marker = getmetatable((select(i,...)))\n        if marker==spread or marker==kw or marker==named then\n            local a,k = R.args(...)\n            if #k.order>0 then a[#a+1]=R.kw(k) end\n            return fn(unpack(a))\n        end\n    end\n    return fn(...)\nend\n\nlocal callable = {__call=function(self,...) return R.call(self.fn,...) end}\nlocal nameKey,docKey,wrappedKey = R.atom('name'),R.atom('doc'),R.atom('wrapped')\nfunction R.fn(name,fn,doc)\n    return setmetatable({kind='Fn',fn=R.catch(fn),[nameKey]=name,[docKey]=doc or R.None,[wrappedKey]=R.None}, callable)\nend\nR.FunTools = {__module=true}\nfunction R.FunTools.wraps(original)\n    return function(wrapper)\n        if type(wrapper)=='function' then wrapper=R.fn(original[nameKey],wrapper) end\n        wrapper[nameKey],wrapper[docKey],wrapper[wrappedKey] = original[nameKey],original[docKey],original\n        return wrapper\n    end\nend\nfunction R.field(v,name)\n    if v.__module then\n        assert(v[name]~=nil,'unknown field: '..name)\n        return v[name]\n    end\n    return R.get(v,R.atom(name))\nend\nfunction R.dot(receiver,name,fallback,...)\n    if receiver==R.C then return R.call(R.C[name],...) end\n    if type(receiver)=='table' and receiver.__module then\n        assert(name:sub(1,1)~='_', 'private module field: '..name)\n        local field = R.get(receiver,name)\n        assert(field~=nil, 'unknown module field: '..name)\n        return R.call(field,...)\n    end\n    if type(receiver)=='table' and (receiver.entries or receiver.kind=='Fn') then\n        local field=R.get(receiver,R.atom(name))\n        if field~=nil then return R.call(field,...) end\n    end\n    return R.call(fallback,receiver,...)\nend\n\nlocal function kind(v)\n    if R.numeric(v) then return 'Num' end\n    local t = type(v)\n    if t=='table' then return rawget(v,'kind') or t end\n    if t=='string' then return 'Str' end\n    if t=='boolean' then return 'Bool' end\n    if t=='function' then return 'Fn' end\n    return t\nend\n\n-- Split only outside nested generic arguments.\nlocal function split(s,sep)\n    local parts,start,depth = {},1,0\n    for i=1,#s do\n        local c=s:sub(i,i)\n        if c=='[' or c=='<' or c=='{' then depth=depth+1\n        elseif c==']' or c=='>' or c=='}' then depth=depth-1\n        elseif depth==0 and c==sep then\n            parts[#parts+1]=s:sub(start,i-1)\n            start=i+1\n        end\n    end\n    parts[#parts+1]=s:sub(start)\n    return parts\nend\nlocal function isChar(v)\n    return type(v)=='string' and v:match('^[%z\\1-\\127\\194-\\244][\\128-\\191]*$')~=nil\nend\nlocal function dynamicType(v)\n    local t=kind(v)\n    if t=='Num' then return R.numberKey(v):find('%.') and 'Decimal' or 'Int' end\n    if t=='Str' and isChar(v) then return 'Char' end\n    return t\nend\nlocal function matches(v,s,G)\n    local union=split(s,'|')\n    if #union>1 then\n        -- Only commit bindings from a successful alternative.\n        for _,alt in ipairs(union) do\n            local trial=setmetatable({}, {__index=G})\n            if matches(v,alt,trial) then\n                for name,t in pairs(trial) do G[name]=t end\n                return true\n            end\n        end\n        return false\n    end\n    local record,keys=s:match('^([%w_]+)%%{(.*)}$')\n    if record then\n        if kind(v)~=record or type(v)~='table' or not v.entries then return false end\n        local required,extras={},{}\n        for k in keys:gmatch('[^,]+') do\n            local prefix=k:sub(1,1)\n            if prefix==\"'\" then extras[#extras+1]=k\n            else\n                local key\n                if prefix=='@' then key=R.atom(k:sub(2))\n                else key=k:sub(2):gsub('..',function(pair) return string.char(tonumber(pair,16)) end) end\n                if R.get(v,key)==nil then return false end\n                required[key]=true\n            end\n        end\n        if #extras==0 then return true end\n        local function accepts(extra,t)\n            local g=G[extra]\n            if g==nil then return true end\n            if type(g)=='string' then return g==t end\n            if type(g)=='table' then return g[t]==true end\n            return false\n        end\n        local function repr(key)\n            if type(key)=='string' then return 's'..key end\n            if R.numeric(key) then return 'n'..R.numberKey(key) end\n            if type(key)=='table' and key.kind=='Atom' then return 'a'..key.name end\n            return type(key)..R.str(key)\n        end\n        local available={}\n        for _,e in ipairs(v.order) do\n            if not required[e.key] then\n                available[#available+1]={key=e.key,type=dynamicType(e.key)}\n            end\n        end\n        table.sort(available,function(a,b)\n            if a.type~=b.type then return a.type<b.type end\n            return repr(a.key)<repr(b.key)\n        end)\n        local assignment,used,results={},{},{}\n        local found=false\n        local function search(pos)\n            if pos>#extras then\n                found=true\n                for i,extra in ipairs(extras) do\n                    local set=results[extra]\n                    if not set then set={}; results[extra]=set end\n                    set[assignment[i]]=true\n                end\n                return\n            end\n            local extra=extras[pos]\n            for idx,cand in ipairs(available) do\n                if not used[idx] and accepts(extra,cand.type) then\n                    used[idx]=true\n                    assignment[pos]=cand.type\n                    search(pos+1)\n                    used[idx]=false\n                    assignment[pos]=nil\n                end\n            end\n        end\n        search(1)\n        if not found then return false end\n        for extra,set in pairs(results) do G[extra]=set end\n        return true\n    end\n    local base,args=s:match('^([%w_]+)%[(.*)%]$')\n    if not base then base,args=s:match('^([%w_]+)<(.*)>$') end\n    if not base then base,args=s:match(\"^([%w_]+)('[%w_]+)$\") end\n    base=base or s\n    if base=='Any' then return true end\n    if base:sub(1,1)==\"'\" then\n        local t=dynamicType(v)\n        if type(G[base])=='table' then\n            if not G[base][t] then return false end\n            G[base]=t\n            return true\n        end\n        if G[base] then return G[base]==t end\n        G[base]=t\n        return true\n    end\n    if base=='Option' then return v==R.None or (R.is(v,'Some',1) and (not args or matches(v[1],args,G))) end\n    if base=='Result' then return R.is(v,'Ok',1) or R.is(v,'Err',1) end\n    if base=='Decimal' then return R.numeric(v) end\n    if base=='Char' then return isChar(v) end\n    if base=='Number' then return R.numeric(v) end\n    if base=='Int' then return R.numeric(v) and not R.numberKey(v):find('%.') end\n    if kind(v)~=base then return false end\n    if not args then return true end\n    local types=split(args,',')\n    if base=='List' then\n        if #types~=1 then return false end\n        for _,x in ipairs(v) do if not matches(x,types[1],G) then return false end end\n    elseif base=='Map' then\n        if #types~=2 then return false end\n        for _,e in ipairs(v.order) do\n            if not matches(e.key,types[1],G) or not matches(e.value,types[2],G) then return false end\n        end\n    elseif base=='Tuple' then\n        if #types~=#v then return false end\n        for i,t in ipairs(types) do if not matches(v[i],t,G) then return false end end\n    end\n    return true\nend\nfunction R.typed(value,s,G,label)\n    assert(matches(value,(s:gsub('%s+','')),G or {}), 'expected '..(label or s)..', got '..kind(value))\n    return value\nend\nR.listAssign = R.assign\nfunction R.assign(old,new)\n    assert(kind(old)==kind(new), 'cannot assign '..kind(new)..' to '..kind(old))\n    return new\nend\n\nR.ops = {}\nlocal active = setmetatable({}, {__mode='k'})\nfunction R.bin(op,a,b)\n    local fn=R.ops[op]\n    if fn then\n        -- Re-entering the same operator from its overload uses the built-in.\n        local thread=coroutine.running() or R\n        local busy=active[thread] or {}\n        if not busy[op] then\n            active[thread],busy[op]=busy,true\n            local ok,result=pcall(R.call,fn,a,b)\n            busy[op]=nil\n            if not ok then error(result,0) end\n            return result\n        end\n    end\n    if op=='in' then return R.contains(b,a) end\n        if op=='is' then return rawequal(a,b) end\n        if op=='==' then return R.eq(a,b) end\n    if op=='!=' or op=='~=' then return not R.eq(a,b) end\n    local cmp\n    if R.numeric(a) and R.numeric(b) then\n        if op~='<' and op~='>' and op~='<=' and op~='>=' then return R.arith(op,a,b) end\n        cmp=R.compare(a,b)\n    elseif type(a)=='string' and type(b)=='string' then\n        if op=='+' or op=='..' then return a..b end\n        if op=='/' then\n            if a=='' then return b end\n            return (a:gsub('/+$',''))..'/'..(b:gsub('^/+',''))\n        end\n        cmp=a==b and 0 or (a<b and -1 or 1)\n    end\n    if cmp then\n        if op=='<' then return cmp<0 end\n        if op=='>' then return cmp>0 end\n        if op=='<=' then return cmp<=0 end\n        if op=='>=' then return cmp>=0 end\n    end\n    error('unsupported operator: '..kind(a)..' '..op..' '..kind(b))\nend\n\n-- ",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"?"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," raises an unwind marker that R.catch turns into an early return from\n-- the innermost R.fn call. This keeps ? usable inside short-circuit\n-- expressions, arguments, closures and if-expressions.\nlocal unwind = {}\nfunction R.propagate(v)\n    if R.is(v,'Err') or v==R.None then\n        error({[unwind]=true,value=v},0)\n    end\n    assert(R.is(v,'Ok',1) or R.is(v,'Some',1),'expected Result or Option')\n    return v[1]\nend\nfunction R.catch(fn)\n    return function(...)\n        local ok,value=pcall(fn,...)\n        if ok then return value end\n        if type(value)=='table' and value[unwind] then return value.value end\n        error(value,0)\n    end\nend\nend\n\n-- Higher-level pure Lua standard library used by the implicit Prelude.\ndo\nlocal task_join = R.join\nlocal function kind(v) return type(v)=='table' and v.kind or nil end\nlocal function is_some(v) return R.is(v,'Some',1) end\nlocal function is_ok(v) return R.is(v,'Ok',1) end\nlocal function is_err(v) return R.is(v,'Err',1) end\nlocal function present(v) return is_some(v) or is_ok(v) end\nlocal function message(v)\n    if type(v)=='string' then return v end\n    return R.str(v)\nend\nlocal function order(a,b)\n    if R.numeric(a) and R.numeric(b) then return R.compare(a,b) end\n    if a < b then return -1 end\n    if a > b then return 1 end\n    return 0\nend\nlocal function utf8chars(s)\n    local out = {}\n    local i,n = 1,#s\n    while i <= n do\n        local b = s:byte(i)\n        local width = 1\n        if b >= 240 then width = 4 elseif b >= 224 then width = 3 elseif b >= 192 then width = 2 end\n        if i + width - 1 > n then width = 1 end\n        out[#out+1] = s:sub(i,i+width-1)\n        i = i + width\n    end\n    return out\nend\n\n-- ---- strings ----\nfunction R.split(text, separator)\n    assert(type(text)=='string' and type(separator)=='string','split expects strings')\n    local out = R.list()\n    if separator == '' then\n        out = utf8chars(text)\n        return out\n    end\n    local pos = 1\n    while true do\n        local first,last = text:find(separator,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        pos = last + 1\n    end\n    return out\nend\nfunction R.join(items, separator)\n    if separator == nil then return task_join(items) end\n    assert(type(separator)=='string','join separator must be a string')\n    local parts = {}\n    local i = 0\n    for value in R.iter(items) do\n        i = i + 1\n        parts[i] = type(value)=='string' and value or R.str(value)\n    end\n    return table.concat(parts,separator)\nend\nfunction R.lower(text)\n    assert(type(text)=='string','lower expects a string')\n    return string.lower(text)\nend\nfunction R.upper(text)\n    assert(type(text)=='string','upper expects a string')\n    return string.upper(text)\nend\nfunction R.trim(text)\n    assert(type(text)=='string','trim expects a string')\n    return (text:gsub('^%s+',''):gsub('%s+$',''))\nend\nfunction R.trim_start(text)\n    assert(type(text)=='string','trim_start expects a string')\n    return (text:gsub('^%s+',''))\nend\nfunction R.trim_end(text)\n    assert(type(text)=='string','trim_end expects a string')\n    return (text:gsub('%s+$',''))\nend\nfunction R.starts_with(text,prefix)\n    assert(type(text)=='string' and type(prefix)=='string','starts_with expects strings')\n    return text:sub(1,#prefix) == prefix\nend\nfunction R.ends_with(text,suffix)\n    assert(type(text)=='string' and type(suffix)=='string','ends_with expects strings')\n    return suffix == '' or text:sub(#text-#suffix+1) == suffix\nend\nfunction R.replace(text,old,new)\n    assert(type(text)=='string' and type(old)=='string' and type(new)=='string','replace expects strings')\n    if old == '' then return text end\n    local out,pos = {},1\n    while true do\n        local first,last = text:find(old,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        out[#out+1] = new\n        pos = last + 1\n    end\n    return table.concat(out)\nend\nfunction R.utf8_len(text)\n    assert(type(text)=='string','utf8_len expects a string')\n    return #utf8chars(text)\nend\nfunction R.utf8_chars(text)\n    assert(type(text)=='string','utf8_chars expects a string')\n    local out = R.list()\n    for _,ch in ipairs(utf8chars(text)) do out[#out+1] = ch end\n    return out\nend\nfunction R.utf8_slice(text,first,last)\n    assert(type(text)=='string','utf8_slice expects a string')\n    local chars = utf8chars(text)\n    local i = first and tonumber(R.numberKey(first)) or 0\n    local j = last and tonumber(R.numberKey(last)) or #chars\n    assert(i >= 0 and j >= i and j <= #chars,'utf8_slice out of bounds')\n    local out = {}\n    for p=i+1,j do out[#out+1] = chars[p] end\n    return table.concat(out)\nend\n\n-- ---- Option and Result ----\nfunction R.is_some(v) return is_some(v) end\nfunction R.is_none(v) return v == R.None end\nfunction R.is_ok(v) return is_ok(v) end\nfunction R.is_err(v) return is_err(v) end\nfunction R.ok(v)\n    if is_ok(v) then return R.Some(v[1]) end\n    if is_err(v) then return R.None end\n    if v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.err(v)\n    if is_err(v) then return R.Some(v[1]) end\n    if is_ok(v) then return R.None end\n    error('expected Result')\nend\nfunction R.unwrap(v)\n    if present(v) then return v[1] end\n    if v == R.None then error('called unwrap on None') end\n    if is_err(v) then error('called unwrap on Err: '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.unwrap_err(v)\n    if is_err(v) then return v[1] end\n    if is_ok(v) then error('called unwrap_err on Ok: '..R.str(v[1])) end\n    error('expected Result')\nend\nfunction R.expect(v,text)\n    if present(v) then return v[1] end\n    local msg = message(text)\n    if v == R.None then error(msg..': None') end\n    if is_err(v) then error(msg..': '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.expect_err(v,text)\n    if is_err(v) then return v[1] end\n    local msg = message(text)\n    if is_ok(v) then error(msg..': Ok('..R.str(v[1])..')') end\n    error('expected Result')\nend\nfunction R.unwrap_or(v,fallback)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.unwrap_or_else(v,fn)\n    if present(v) then return v[1] end\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.map_err(v,fn)\n    if is_err(v) then return R.Err(fn(v[1])) end\n    if is_ok(v) or v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.and_then(v,fn)\n    if v == R.None or is_err(v) then return v end\n    if present(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.or_else(v,fn)\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    if present(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.option_or(v,fallback)\n    if present(v) then return v end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.ok_or(v,err)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(err) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.ok_or_else(v,fn)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(fn()) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.is_some_and(v,predicate)\n    if not is_some(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.is_ok_and(v,predicate)\n    if not is_ok(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.inspect(v,fn)\n    if present(v) then fn(v[1]) end\n    return v\nend\nfunction R.map_or(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.map_or_else(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None then return fallback() end\n    if is_err(v) then return fallback(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.flatten(v)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return v end\n    error('expected Option or Result')\nend\n\n-- ---- collections ----\nfunction R.flat_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        for nested in R.iter(fn(value)) do out[#out+1] = nested end\n    end\n    return out\nend\nfunction R.filter_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        local mapped = fn(value)\n        if is_some(mapped) then out[#out+1] = mapped[1] end\n    end\n    return out\nend\nfunction R.partition(items,predicate)\n    local yes,no = R.list(),R.list()\n    for value in R.iter(items) do\n        if predicate(value) then yes[#yes+1] = value else no[#no+1] = value end\n    end\n    return R.tuple(yes,no)\nend\nfunction R.group_by(items,keyfn)\n    local out = R.map('',{})\n    for value in R.iter(items) do\n        local key = keyfn(value)\n        local bucket = R.get(out,key)\n        if bucket == nil then bucket = R.list(); R.set(out,key,bucket) end\n        bucket[#bucket+1] = value\n    end\n    return out\nend\nfunction R.unique(items)\n    local out = R.list()\n    for value in R.iter(items) do\n        local exists = false\n        for _,seen in ipairs(out) do if R.eq(seen,value) then exists = true; break end end\n        if not exists then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.take(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'take count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then break end\n        out[#out+1] = value; i = i + 1\n    end\n    return out\nend\nfunction R.skip(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'skip count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then out[#out+1] = value end\n        i = i + 1\n    end\n    return out\nend\nfunction R.take_while(items,predicate)\n    local out = R.list()\n    for value in R.iter(items) do\n        if not predicate(value) then break end\n        out[#out+1] = value\n    end\n    return out\nend\nfunction R.skip_while(items,predicate)\n    local out, keeping = R.list(),false\n    for value in R.iter(items) do\n        if not keeping and not predicate(value) then keeping = true end\n        if keeping then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.min_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) < 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.max_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) > 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.sort_by(items,keyfn)\n    local out = R.collect(items)\n    local keyed = {}\n    for i,value in ipairs(out) do keyed[i] = {value=value, key=keyfn(value), index=i} end\n    table.sort(keyed,function(a,b)\n        local c = order(a.key,b.key)\n        if c ~= 0 then return c < 0 end\n        return a.index < b.index\n    end)\n    for i,item in ipairs(keyed) do out[i] = item.value end\n    return out\nend\nfunction R.index_of(items,value) return R.find(items,value) end\nfunction R.sum_by(items,fn)\n    local sum = 0\n    for value in R.iter(items) do sum = R.arith('+',sum,fn(value)) end\n    return sum\nend\n\n-- ---- maps ----\nfunction R.entries(m)\n    assert(type(m)=='table' and m.entries,'entries expects a Map')\n    local out = R.list()\n    for tuple in R.iter(m) do out[#out+1] = tuple end\n    return out\nend\nfunction R.has_key(m,key)\n    assert(type(m)=='table' and m.entries,'has_key expects a Map')\n    return R.get(m,key) ~= nil\nend\nfunction R.get_or(m,key,fallback)\n    local value = R.get(m,key)\n    if value == nil then return fallback end\n    return value\nend\nfunction R.merge(a,b)\n    assert(type(a)=='table' and a.entries and type(b)=='table' and b.entries,'merge expects Maps')\n    local name = a.kind == 'Map' and '' or a.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(a.order) do R.set(out,e.key,e.value) end\n    for _,e in ipairs(b.order) do R.set(out,e.key,e.value) end\n    return out\nend\nfunction R.map_values(m,fn)\n    assert(type(m)=='table' and m.entries,'map_values expects a Map')\n    local name = m.kind == 'Map' and '' or m.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(m.order) do R.set(out,e.key,fn(e.value)) end\n    return out\nend\nfunction R.put(m,key,value)\n    assert(type(m)=='table' and m.entries,'put expects a Map')\n    R.set(m,key,value)\n    return m\nend\nfunction R.update(m,key,fn)\n    assert(type(m)=='table' and m.entries,'update expects a Map')\n    local current = R.get(m,key)\n    if current == nil then return m end\n    R.set(m,key,fn(current))\n    return m\nend\n\n-- ---- files, environment and paths ----\nlocal function io_available() return type(io)=='table' and io.open ~= nil end\nfunction R.cli_args()\n    local out = R.list()\n    if type(arg) ~= 'table' then return out end\n    local n = 0\n    for k in pairs(arg) do if type(k)=='number' and k > n then n = k end end\n    for i=1,n do out[#out+1] = tostring(arg[i]) end\n    return out\nend\nfunction R.env(name)\n    assert(type(name)=='string','env expects a variable name')\n    local ok,value = pcall(function() return os.getenv(name) end)\n    if not ok or value == nil then return R.None end\n    return R.Some(value)\nend\nfunction R.read_file(path)\n    assert(type(path)=='string','read_file expects a path')\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'rb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local data = f:read('*a')\n    f:close()\n    if data == nil then return R.Err('cannot read file') end\n    return R.Ok(data)\nend\nfunction R.write_file(path,data)\n    assert(type(path)=='string','write_file expects a path')\n    if type(data) ~= 'string' then data = R.str(data) end\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'wb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local ok,writeErr = f:write(data)\n    f:close()\n    if not ok then return R.Err(writeErr or 'cannot write file') end\n    return R.Ok(true)\nend\nfunction R.read_stdin()\n    if type(io) ~= 'table' or io.read == nil then return R.Err('io library unavailable') end\n    local data = io.read('*a')\n    if data == nil then return R.Err('cannot read stdin') end\n    return R.Ok(data)\nend\nfunction R.exit(code)\n    local n = code and tonumber(R.numberKey(code)) or 0\n    if os and os.exit then os.exit(n) end\n    return R.None\nend\nfunction R.path_join(a,b)\n    assert(type(a)=='string' and type(b)=='string','path_join expects strings')\n    if b:sub(1,1) == '/' or a == '' then return b end\n    if b == '' then return a end\n    if a:sub(-1) == '/' then return a..b end\n    return a..'/'..b\nend\nfunction R.path_dirname(path)\n    assert(type(path)=='string','path_dirname expects a string')\n    local trimmed = path:gsub('/+$','')\n    local i = trimmed:match('^.*()/')\n    if not i then return '.' end\n    if i == 1 then return '/' end\n    return trimmed:sub(1,i-1)\nend\nfunction R.path_basename(path)\n    assert(type(path)=='string','path_basename expects a string')\n    local trimmed = path:gsub('/+$','')\n    return trimmed:match('([^/]*)$') or ''\nend\nfunction R.path_ext(path)\n    assert(type(path)=='string','path_ext expects a string')\n    local base = path:match('([^/]*)$') or ''\n    local dot = base:match('()%.')\n    while dot do\n        local nextDot = base:match('()%.',dot+1)\n        if not nextDot then break end\n        dot = nextDot\n    end\n    if not dot or dot == 1 then return '' end\n    return base:sub(dot)\nend\nend\n\n\ndo\nlocal unpack = table.unpack or unpack\nlocal function wrap(lib,name)\n    return function(...)\n        local fn=assert(lib and lib[name], 'Lua library function unavailable: '..name)\n        local args = {...}\n        for i=1,#args do\n            local v=args[i]\n            if type(v)=='table' and R.numeric(v) then\n                args[i]=tonumber(R.numberKey(v))\n            end\n        end\n        local result = fn(unpack(args))\n        if result == nil then return R.None end\n        return result\n    end\nend\nR.Lua = {__module=true}\nR.Lua.string={__module=true}\nR.Lua.string.len=wrap(string,\"len\")\nR.Lua.string.lower=wrap(string,\"lower\")\nR.Lua.string.upper=wrap(string,\"upper\")\nR.Lua.string.reverse=wrap(string,\"reverse\")\nR.Lua.string.sub=wrap(string,\"sub\")\nR.Lua.string.rep=wrap(string,\"rep\")\nR.Lua.string.char=wrap(string,\"char\")\nR.Lua.string.format=wrap(string,\"format\")\nR.Lua.string.find=wrap(string,\"find\")\nR.Lua.string.match=wrap(string,\"match\")\nR.Lua.string.gmatch=wrap(string,\"gmatch\")\nR.Lua.string.gsub=wrap(string,\"gsub\")\nR.Lua.string.byte=wrap(string,\"byte\")\nR.Lua.math={__module=true}\nR.Lua.math.abs=wrap(math,\"abs\")\nR.Lua.math.ceil=wrap(math,\"ceil\")\nR.Lua.math.floor=wrap(math,\"floor\")\nR.Lua.math.sqrt=wrap(math,\"sqrt\")\nR.Lua.math.exp=wrap(math,\"exp\")\nR.Lua.math.log=wrap(math,\"log\")\nR.Lua.math.sin=wrap(math,\"sin\")\nR.Lua.math.cos=wrap(math,\"cos\")\nR.Lua.math.tan=wrap(math,\"tan\")\nR.Lua.math.rad=wrap(math,\"rad\")\nR.Lua.math.deg=wrap(math,\"deg\")\nR.Lua.math.min=wrap(math,\"min\")\nR.Lua.math.max=wrap(math,\"max\")\nR.Lua.math.fmod=wrap(math,\"fmod\")\nR.Lua.math.modf=function(x) local a,c=math.modf(tonumber(R.numberKey(x)) or x); return R.tuple(a,c) end\nR.Lua.math.random=wrap(math,\"random\")\nR.Lua.math.randomseed=wrap(math,\"randomseed\")\nR.Lua.table={__module=true}\nR.Lua.table.concat=wrap(table,\"concat\")\nR.Lua.table.insert=wrap(table,\"insert\")\nR.Lua.table.remove=wrap(table,\"remove\")\nR.Lua.table.sort=wrap(table,\"sort\")\nR.Lua.table.pack=wrap(table,\"pack\")\nR.Lua.os={__module=true}\nR.Lua.os.clock=wrap(os,\"clock\")\nR.Lua.os.time=wrap(os,\"time\")\nR.Lua.os.date=wrap(os,\"date\")\nend\n\n\ndo\n-- R.typed asserts on mismatch and can return false on success.\nfunction R.patternTyped(v,t,G)\n    local ok = pcall(R.typed,v,t,G)\n    return ok\nend\nfunction R.patternShape(v,tag)\n    return not v.entries and (v.tag==true)==tag\nend\nfunction R.patternMap(v,name)\n    return type(v)=='table' and v.entries~=nil and (name=='' or R.is(v,name))\nend\nfunction R.patternList(v,n)\n    return R.is(v,'List') and R.len(v)>=n\nend\nfunction R.patternPrefix(v,p)\n    return type(v)=='string' and v:sub(1,#p)==p\nend\nfunction R.patternAfter(v,p)\n    return v:sub(#p+1)\nend\nfunction R.patternArgs(a,k,names,rest,kw)\n    if not rest and #a>#names then return false end\n    local used={}\n    local count=0\n    for i,name in ipairs(names) do\n        if i<=#a then\n            if name and R.get(k,name)~=nil then return false end\n        else\n            if not name or used[name] or R.get(k,name)==nil then return false end\n            used[name]=true\n            count=count+1\n        end\n    end\n    return kw or count==R.len(k)\nend\nfunction R.patternArg(a,k,i,name)\n    if i<#a then return R.get(a,i) end\n    return R.get(k,name)\nend\nfunction R.patternRest(a,n)\n    local t=R.list()\n    for i=n+1,#a do t[#t+1]=a[i] end\n    return t\nend\nfunction R.patternKeys(k,names)\n    local used,t={},R.map('',{})\n    for _,name in ipairs(names) do if name then used[name]=true end end\n    for _,e in ipairs(k.order) do\n        if not used[e.key] then R.set(t,e.key,e.value) end\n    end\n    return t\nend\nend\n\nlocal P = {}\nP[\"filter\"] = R.fn(\"filter\",assert(R[\"filter\"]),\"Keep the elements for which predicate returns true. Returns a new list in encounter order and leaves the input unchanged.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2, 3].filter(|n|{n > 1})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 3]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"map\"] = R.fn(\"map\",assert(R[\"transform\"]),\"Apply transform to each element and return the results in a new list.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2].map(|n|{n * 2})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 4]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"transform\"] = R.fn(\"transform\",assert(R[\"transform\"]),\"Apply a function to each element and collect the results in order.\")\nP[\"size\"] = R.fn(\"size\",assert(R[\"size\"]),\"Count the elements in a collection, entries in a map, or bytes in a string.\")\nP[\"len\"] = R.fn(\"len\",assert(R[\"len\"]),\"Return the number of elements, map entries, or string bytes.\")\nP[\"empty\"] = R.fn(\"empty\",assert(R[\"empty\"]),\"Return true if the collection has no elements.\")\nP[\"all\"] = R.fn(\"all\",assert(R[\"all\"]),\"Return true if every element satisfies predicate. An empty input returns true.\")\nP[\"any\"] = R.fn(\"any\",assert(R[\"any\"]),\"Return true as soon as an element satisfies predicate. An empty input returns false.\")\nP[\"for_each\"] = R.fn(\"for_each\",assert(R[\"for_each\"]),\"Call action once for each element in iteration order.\")\nP[\"sum\"] = R.fn(\"sum\",assert(R[\"sum\"]),\"Add all elements, starting from zero.\")\nP[\"reduce\"] = R.fn(\"reduce\",assert(R[\"reduce\"]),\"Combine elements from left to right. Without an initial value the first element becomes the accumulator.\")\nP[\"fold\"] = R.fn(\"fold\",assert(R[\"fold\"]),\"Start with initial and call combine(accumulator, element) for each element.\")\nP[\"collect\"] = R.fn(\"collect\",assert(R[\"collect\"]),\"Copy an iterable into a new list, consuming an iterator if supplied.\")\nP[\"enumerate\"] = R.fn(\"enumerate\",assert(R[\"enumerate\"]),\"Yield (index, element) pairs. The first index defaults to zero.\")\nP[\"range\"] = R.fn(\"range\",assert(R[\"range\"]),\"Yield numbers up to but excluding stop. Start defaults to zero and step to one. The step must be nonzero.\")\nP[\"zip\"] = R.fn(\"zip\",assert(R[\"zip\"]),\"Pair corresponding elements in order, stopping at the shorter input.\")\nP[\"keys\"] = R.fn(\"keys\",assert(R[\"keys\"]),\"Return the keys in insertion order.\")\nP[\"values\"] = R.fn(\"values\",assert(R[\"values\"]),\"Return the values in key insertion order.\")\nP[\"at\"] = R.fn(\"at\",assert(R[\"at\"]),\"Return the element at a zero-based index. An invalid index raises an error.\")\nP[\"front\"] = R.fn(\"front\",assert(R[\"front\"]),\"Return the first element. An empty list raises an error.\")\nP[\"back\"] = R.fn(\"back\",assert(R[\"back\"]),\"Return the last element. An empty list raises an error.\")\nP[\"capacity\"] = R.fn(\"capacity\",assert(R[\"capacity\"]),\"Return the logical capacity, which is at least the current size.\")\nP[\"reserve\"] = R.fn(\"reserve\",assert(R[\"reserve\"]),\"Raise the logical capacity to at least count without changing the size.\")\nP[\"shrink_to_fit\"] = R.fn(\"shrink_to_fit\",assert(R[\"shrink_to_fit\"]),\"Set the logical capacity to the current size and return the same list.\")\nP[\"insert\"] = R.fn(\"insert\",assert(R[\"insert\"]),\"Insert value before the zero-based index and return the modified list.\")\nP[\"push_back\"] = R.fn(\"push_back\",assert(R[\"push_back\"]),\"Append value in place and return the same list.\")\nP[\"push_front\"] = R.fn(\"push_front\",assert(R[\"push_front\"]),\"Insert value at the beginning and return the modified list.\")\nP[\"push\"] = R.fn(\"push\",assert(R[\"push_back\"]),\"Append value in place. Alias for push_back.\")\nP[\"append\"] = R.fn(\"append\",assert(R[\"push_back\"]),\"Append one value and return the modified list.\")\nP[\"emplace_back\"] = R.fn(\"emplace_back\",assert(R[\"push_back\"]),\"Append one value in place. Alias for push_back.\")\nP[\"remove\"] = R.fn(\"remove\",assert(R[\"remove\"]),\"Remove and return the element at a zero-based index.\")\nP[\"pop_back\"] = R.fn(\"pop_back\",assert(R[\"pop_back\"]),\"Remove and return the last element. An empty list raises an error.\")\nP[\"pop_front\"] = R.fn(\"pop_front\",assert(R[\"pop_front\"]),\"Remove and return the first element. An empty list raises an error.\")\nP[\"pop\"] = R.fn(\"pop\",assert(R[\"pop_back\"]),\"Remove and return the last element. Alias for pop_back.\")\nP[\"erase\"] = R.fn(\"erase\",assert(R[\"erase\"]),\"Remove a key or index, or erase the half-open interval [start, stop) in place.\")\nP[\"clear\"] = R.fn(\"clear\",assert(R[\"clear\"]),\"Remove all elements or entries and return the same collection.\")\nP[\"resize\"] = R.fn(\"resize\",assert(R[\"resize\"]),\"Change the list size in place. New positions hold fill, defaulting to None.\")\nP[\"extend\"] = R.fn(\"extend\",assert(R[\"extend\"]),\"Append every element of other and return the modified list.\")\nP[\"assign\"] = R.fn(\"assign\",assert(R[\"listAssign\"]),\"Replace the contents with elements from another iterable or count copies of value.\")\nP[\"slice\"] = R.fn(\"slice\",assert(R[\"slice\"]),\"Copy elements from start inclusive to stop exclusive. Omitted bounds default to zero and the list size.\")\nP[\"swap\"] = R.fn(\"swap\",assert(R[\"swap\"]),\"Exchange the contents of two lists or swap two indexed elements in place.\")\nP[\"reverse\"] = R.fn(\"reverse\",assert(R[\"reverse\"]),\"Reverse the list in place and return it.\")\nP[\"sort\"] = R.fn(\"sort\",assert(R[\"sort\"]),\"Sort the list in place. An optional comparator returns true when its first argument belongs before its second.\")\nP[\"sorted\"] = R.fn(\"sorted\",assert(R[\"sorted\"]),\"Return a sorted copy without changing the input. The optional comparator must not block.\")\nP[\"find_if\"] = R.fn(\"find_if\",assert(R[\"find_if\"]),\"Return the zero-based index of the first matching element, or -1 if none matches.\")\nP[\"find\"] = R.fn(\"find\",assert(R[\"find\"]),\"Return the first zero-based index of value, or -1 if absent.\")\nP[\"contains\"] = R.fn(\"contains\",assert(R[\"contains\"]),\"Test whether the collection contains value. For maps this tests key membership.\")\nP[\"count\"] = R.fn(\"count\",assert(R[\"count\"]),\"Count the elements equal to value.\")\nP[\"split\"] = R.fn(\"split\",assert(R[\"split\"]),\"Split text by a literal separator. An empty separator splits into UTF-8 characters.\")\nP[\"join\"] = R.fn(\"join\",assert(R[\"join\"]),\"Join values with a separator. With one task argument, wait for the spawned task.\")\nP[\"lower\"] = R.fn(\"lower\",assert(R[\"lower\"]),\"Convert ASCII letters to lowercase.\")\nP[\"upper\"] = R.fn(\"upper\",assert(R[\"upper\"]),\"Convert ASCII letters to uppercase.\")\nP[\"trim\"] = R.fn(\"trim\",assert(R[\"trim\"]),\"Remove leading and trailing whitespace.\")\nP[\"trim_start\"] = R.fn(\"trim_start\",assert(R[\"trim_start\"]),\"Remove leading whitespace.\")\nP[\"trim_end\"] = R.fn(\"trim_end\",assert(R[\"trim_end\"]),\"Remove trailing whitespace.\")\nP[\"starts_with\"] = R.fn(\"starts_with\",assert(R[\"starts_with\"]),\"Return true when text starts with prefix.\")\nP[\"ends_with\"] = R.fn(\"ends_with\",assert(R[\"ends_with\"]),\"Return true when text ends with suffix.\")\nP[\"replace\"] = R.fn(\"replace\",assert(R[\"replace\"]),\"Replace every plain occurrence of old with new.\")\nP[\"utf8_len\"] = R.fn(\"utf8_len\",assert(R[\"utf8_len\"]),\"Count Unicode code points in text.\")\nP[\"utf8_chars\"] = R.fn(\"utf8_chars\",assert(R[\"utf8_chars\"]),\"Split text into single UTF-8 characters.\")\nP[\"utf8_slice\"] = R.fn(\"utf8_slice\",assert(R[\"utf8_slice\"]),\"Extract a zero-based half-open slice by Unicode code points.\")\nP[\"is_some\"] = R.fn(\"is_some\",assert(R[\"is_some\"]),\"Return true when value is Some.\")\nP[\"is_none\"] = R.fn(\"is_none\",assert(R[\"is_none\"]),\"Return true when value is None.\")\nP[\"is_ok\"] = R.fn(\"is_ok\",assert(R[\"is_ok\"]),\"Return true when value is Ok.\")\nP[\"is_err\"] = R.fn(\"is_err\",assert(R[\"is_err\"]),\"Return true when value is Err.\")\nP[\"ok\"] = R.fn(\"ok\",assert(R[\"ok\"]),\"Convert a Result to Option: Ok(x) becomes Some(x), Err becomes None.\")\nP[\"err\"] = R.fn(\"err\",assert(R[\"err\"]),\"Convert a Result to Option: Err(e) becomes Some(e), Ok becomes None.\")\nP[\"unwrap\"] = R.fn(\"unwrap\",assert(R[\"unwrap\"]),\"Unwrap Ok or Some, raising an error for Err or None.\")\nP[\"unwrap_err\"] = R.fn(\"unwrap_err\",assert(R[\"unwrap_err\"]),\"Unwrap the error of Err, raising an error for Ok.\")\nP[\"expect\"] = R.fn(\"expect\",assert(R[\"expect\"]),\"Unwrap Ok or Some, raising message with the failing value otherwise.\")\nP[\"expect_err\"] = R.fn(\"expect_err\",assert(R[\"expect_err\"]),\"Unwrap Err, raising message with Ok otherwise.\")\nP[\"unwrap_or\"] = R.fn(\"unwrap_or\",assert(R[\"unwrap_or\"]),\"Return the contained value, or fallback for Err and None.\")\nP[\"unwrap_or_else\"] = R.fn(\"unwrap_or_else\",assert(R[\"unwrap_or_else\"]),\"Return the contained value, or call fallback lazily for Err or None.\")\nP[\"map_err\"] = R.fn(\"map_err\",assert(R[\"map_err\"]),\"Transform an Err value, leaving Ok and Option values unchanged.\")\nP[\"and_then\"] = R.fn(\"and_then\",assert(R[\"and_then\"]),\"Chain Option or Result computations without nested matching.\")\nP[\"or_else\"] = R.fn(\"or_else\",assert(R[\"or_else\"]),\"Return the value when present, otherwise call a fallback producing a value.\")\nP[\"or\"] = R.fn(\"or\",assert(R[\"option_or\"]),\"Return the value when present, otherwise return the fallback value.\")\nP[\"ok_or\"] = R.fn(\"ok_or\",assert(R[\"ok_or\"]),\"Convert None to Err(err) and Some(x) to Ok(x).\")\nP[\"ok_or_else\"] = R.fn(\"ok_or_else\",assert(R[\"ok_or_else\"]),\"Convert None to Err(fallback()) and Some(x) to Ok(x).\")\nP[\"is_some_and\"] = R.fn(\"is_some_and\",assert(R[\"is_some_and\"]),\"Return true when Some exists and satisfies predicate.\")\nP[\"is_ok_and\"] = R.fn(\"is_ok_and\",assert(R[\"is_ok_and\"]),\"Return true when Ok exists and satisfies predicate.\")\nP[\"inspect\"] = R.fn(\"inspect\",assert(R[\"inspect\"]),\"Call action on the contained value when present and return the original value.\")\nP[\"map_or\"] = R.fn(\"map_or\",assert(R[\"map_or\"]),\"Map or return a default value when Err or None.\")\nP[\"map_or_else\"] = R.fn(\"map_or_else\",assert(R[\"map_or_else\"]),\"Map or call a lazy default function when Err or None.\")\nP[\"flatten\"] = R.fn(\"flatten\",assert(R[\"flatten\"]),\"Flatten a nested Option or Result by one level.\")\nP[\"flat_map\"] = R.fn(\"flat_map\",assert(R[\"flat_map\"]),\"Map each element to an iterable and concatenate the results.\")\nP[\"filter_map\"] = R.fn(\"filter_map\",assert(R[\"filter_map\"]),\"Map elements and keep only Some results.\")\nP[\"partition\"] = R.fn(\"partition\",assert(R[\"partition\"]),\"Split elements into a tuple of passing and failing lists.\")\nP[\"group_by\"] = R.fn(\"group_by\",assert(R[\"group_by\"]),\"Group elements into a Map keyed by the result of key.\")\nP[\"unique\"] = R.fn(\"unique\",assert(R[\"unique\"]),\"Remove duplicate elements while preserving first occurrence order.\")\nP[\"take\"] = R.fn(\"take\",assert(R[\"take\"]),\"Return at most count elements from the front.\")\nP[\"skip\"] = R.fn(\"skip\",assert(R[\"skip\"]),\"Return elements after skipping the first count.\")\nP[\"take_while\"] = R.fn(\"take_while\",assert(R[\"take_while\"]),\"Take elements while predicate is true.\")\nP[\"skip_while\"] = R.fn(\"skip_while\",assert(R[\"skip_while\"]),\"Skip elements while predicate is true, then keep the rest.\")\nP[\"min_by\"] = R.fn(\"min_by\",assert(R[\"min_by\"]),\"Return Some(element) with the smallest key, or None when empty.\")\nP[\"max_by\"] = R.fn(\"max_by\",assert(R[\"max_by\"]),\"Return Some(element) with the largest key, or None when empty.\")\nP[\"sort_by\"] = R.fn(\"sort_by\",assert(R[\"sort_by\"]),\"Return a copy sorted by the key returned from keyfn.\")\nP[\"index_of\"] = R.fn(\"index_of\",assert(R[\"index_of\"]),\"Return the zero-based index of value, or -1 when absent.\")\nP[\"sum_by\"] = R.fn(\"sum_by\",assert(R[\"sum_by\"]),\"Sum values produced by fn for every element.\")\nP[\"entries\"] = R.fn(\"entries\",assert(R[\"entries\"]),\"Return key-value pairs in insertion order.\")\nP[\"has_key\"] = R.fn(\"has_key\",assert(R[\"has_key\"]),\"Return true when key exists in the map.\")\nP[\"get_or\"] = R.fn(\"get_or\",assert(R[\"get_or\"]),\"Return the value for key, or fallback when the key is absent.\")\nP[\"merge\"] = R.fn(\"merge\",assert(R[\"merge\"]),\"Return a new map containing entries of left and right; right wins on duplicates.\")\nP[\"map_values\"] = R.fn(\"map_values\",assert(R[\"map_values\"]),\"Return a new map with transform applied to each entry value.\")\nP[\"put\"] = R.fn(\"put\",assert(R[\"put\"]),\"Set a key in place and return the map.\")\nP[\"update\"] = R.fn(\"update\",assert(R[\"update\"]),\"Replace an existing value with transform(value) and return the map.\")\nP[\"abs\"] = R.fn(\"abs\",assert(R[\"abs\"]),\"Return the absolute value.\")\nP[\"min\"] = R.fn(\"min\",assert(R[\"min\"]),\"Return the smaller of two numbers.\")\nP[\"max\"] = R.fn(\"max\",assert(R[\"max\"]),\"Return the larger of two numbers.\")\nP[\"clamp\"] = R.fn(\"clamp\",assert(R[\"clamp\"]),\"Clamp x into the inclusive range [low, high].\")\nP[\"floor\"] = R.fn(\"floor\",assert(R[\"floor\"]),\"Round down to an integer.\")\nP[\"ceil\"] = R.fn(\"ceil\",assert(R[\"ceil\"]),\"Round up to an integer.\")\nP[\"round\"] = R.fn(\"round\",assert(R[\"round\"]),\"Round to the nearest integer, halves away from zero.\")\nP[\"gcd\"] = R.fn(\"gcd\",assert(R[\"gcd\"]),\"Return the greatest common divisor of two integers.\")\nP[\"divmod\"] = R.fn(\"divmod\",assert(R[\"divmod\"]),\"Return the integer quotient and remainder as a tuple.\")\nP[\"parse_int\"] = R.fn(\"parse_int\",assert(R[\"parse_int\"]),\"Parse a decimal integer, returning None when invalid.\")\nP[\"parse_decimal\"] = R.fn(\"parse_decimal\",assert(R[\"parse_decimal\"]),\"Parse a decimal number, returning None when invalid.\")\nP[\"sqrt\"] = R.fn(\"sqrt\",assert(R[\"sqrt\"]),\"Return the square root with high-precision decimal iteration.\")\nP[\"pow\"] = R.fn(\"pow\",assert(R[\"pow\"]),\"Raise x to an integer power.\")\nP[\"random\"] = R.fn(\"random\",assert(R[\"random\"]),\"Return a random decimal in [0, 1).\")\nP[\"random_int\"] = R.fn(\"random_int\",assert(R[\"random_int\"]),\"Return a random integer in [low, high].\")\nP[\"random_seed\"] = R.fn(\"random_seed\",assert(R[\"random_seed\"]),\"Seed the pseudo-random generator.\")\nP[\"cli_args\"] = R.fn(\"cli_args\",assert(R[\"cli_args\"]),\"Return command line arguments as a list of strings.\")\nP[\"env\"] = R.fn(\"env\",assert(R[\"env\"]),\"Read an environment variable as Option'Str.\")\nP[\"read_file\"] = R.fn(\"read_file\",assert(R[\"read_file\"]),\"Read a whole file as Result'Str'Str.\")\nP[\"write_file\"] = R.fn(\"write_file\",assert(R[\"write_file\"]),\"Write text to a file, returning Ok(true) or Err(message).\")\nP[\"read_stdin\"] = R.fn(\"read_stdin\",assert(R[\"read_stdin\"]),\"Read all of standard input as Result'Str'Str.\")\nP[\"exit\"] = R.fn(\"exit\",assert(R[\"exit\"]),\"Exit the process with an integer status code.\")\nP[\"path_join\"] = R.fn(\"path_join\",assert(R[\"path_join\"]),\"Join two path segments.\")\nP[\"path_dirname\"] = R.fn(\"path_dirname\",assert(R[\"path_dirname\"]),\"Return the directory portion of a path.\")\nP[\"path_basename\"] = R.fn(\"path_basename\",assert(R[\"path_basename\"]),\"Return the final component of a path.\")\nP[\"path_ext\"] = R.fn(\"path_ext\",assert(R[\"path_ext\"]),\"Return the final extension including the dot, or an empty string.\")\n\n\n") end

end
return R.None
end end
error("no matching clause for runtime_bundle") end)
v1024["runtime_bundle"] = v1025
local v1026 = {__module=true}
local v1027
v1027 = R.fn("proj_starts_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v1028 = R.patternArg(A,K,0,"s")
local v1029 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v1028),R.call(P["len"],v1029)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1028,R.num("1"),R.call(P["len"],v1029)),v1029)) end

end
return R.None
end end
error("no matching clause for proj_starts_with") end)
v1026["proj_starts_with"] = v1027
local v1030
v1030 = R.fn("proj_trim",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1031 = R.patternArg(A,K,0,"s")

do
local v1032 = R.num("1")
local v1033 = R.call(P["len"],v1031)
while (R.bin("<=",v1032,v1033) and ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1031,v1032),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1031,v1032),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1031,v1032),R.num("13")))) do
v1032 = R.assign(v1032,R.bin("+",v1032,R.num("1")))
end
while (R.bin(">=",v1033,v1032) and ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1031,v1033),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1031,v1033),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1031,v1033),R.num("13")))) do
v1033 = R.assign(v1033,R.bin("-",v1033,R.num("1")))
end
if R.bin("<",v1033,v1032) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1031,v1032,v1033) end

end
return R.None
end end
error("no matching clause for proj_trim") end)
v1026["proj_trim"] = v1030
local v1034
v1034 = R.fn("proj_split_lines",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1035 = R.patternArg(A,K,0,"src")

do
local v1036 = R.list()
local v1037 = R.num("1")
local v1038 = R.num("1")
local v1039 = R.call(P["len"],v1035)
while R.bin("<=",v1038,v1039) do
local v1040 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1035,v1038)
if (R.bin("==",v1040,R.num("10")) or R.bin("==",v1040,R.num("13"))) then
R.call(P["push_back"],v1036,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1035,v1037,R.bin("-",v1038,R.num("1"))))
if ((R.bin("==",v1040,R.num("13")) and R.bin("<=",R.bin("+",v1038,R.num("1")),v1039)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1035,R.bin("+",v1038,R.num("1"))),R.num("10"))) then
v1038 = R.assign(v1038,R.bin("+",v1038,R.num("1")))
end
v1037 = R.assign(v1037,R.bin("+",v1038,R.num("1")))
end
v1038 = R.assign(v1038,R.bin("+",v1038,R.num("1")))
end
if R.bin("<=",v1037,v1039) then
R.call(P["push_back"],v1036,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1035,v1037,v1039))
end
do return v1036 end

end
return R.None
end end
error("no matching clause for proj_split_lines") end)
v1026["proj_split_lines"] = v1034
local v1041
v1041 = R.fn("proj_find_byte",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","target","from"},false,false) then
local v1042 = R.patternArg(A,K,0,"s")
local v1043 = R.patternArg(A,K,1,"target")
local v1044 = R.patternArg(A,K,2,"from")

do
local v1045 = v1044
local v1046 = R.call(P["len"],v1042)
while R.bin("<=",v1045,v1046) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1042,v1045),v1043) then
do return v1045 end
end
v1045 = R.assign(v1045,R.bin("+",v1045,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_byte") end)
v1026["proj_find_byte"] = v1041
local v1047
v1047 = R.fn("proj_find_sub",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","needle"},false,false) then
local v1048 = R.patternArg(A,K,0,"s")
local v1049 = R.patternArg(A,K,1,"needle")

do
local v1050 = R.call(P["len"],v1048)
local v1051 = R.call(P["len"],v1049)
if R.bin("==",v1051,R.num("0")) then
do return R.num("1") end
end
local v1052 = R.num("1")
while R.bin("<=",R.bin("-",R.bin("+",v1052,v1051),R.num("1")),v1050) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1048,v1052,R.bin("-",R.bin("+",v1052,v1051),R.num("1"))),v1049) then
do return v1052 end
end
v1052 = R.assign(v1052,R.bin("+",v1052,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_sub") end)
v1026["proj_find_sub"] = v1047
local v1053
v1053 = R.fn("proj_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1054 = R.patternArg(A,K,0,"s")

do
local v1055 = R.call(v1041,v1054,R.num("34"),R.num("1"))
if R.bin("<",v1055,R.num("0")) then
do return "" end
end
local v1056 = R.call(v1041,v1054,R.num("34"),R.bin("+",v1055,R.num("1")))
if R.bin("<",v1056,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1054,R.bin("+",v1055,R.num("1")),R.bin("-",v1056,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_quoted") end)
v1026["proj_quoted"] = v1053
local v1057
v1057 = R.fn("proj_all_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1058 = R.patternArg(A,K,0,"s")

do
local v1059 = R.list()
local v1060 = R.num("1")
local v1061 = R.call(P["len"],v1058)
while R.bin("<=",v1060,v1061) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1058,v1060),R.num("34")) then
local v1062 = R.call(v1041,v1058,R.num("34"),R.bin("+",v1060,R.num("1")))
if R.bin("<",v1062,R.num("0")) then
do return v1059 end
end
R.call(P["push_back"],v1059,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1058,R.bin("+",v1060,R.num("1")),R.bin("-",v1062,R.num("1"))))
v1060 = R.assign(v1060,R.bin("+",v1062,R.num("1")))
else
v1060 = R.assign(v1060,R.bin("+",v1060,R.num("1")))
end
end
do return v1059 end

end
return R.None
end end
error("no matching clause for proj_all_quoted") end)
v1026["proj_all_quoted"] = v1057
local v1063
v1063 = R.fn("proj_attr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"rest","key"},false,false) then
local v1064 = R.patternArg(A,K,0,"rest")
local v1065 = R.patternArg(A,K,1,"key")

do
local v1066 = R.call(v1047,v1064,v1065)
if R.bin("<",v1066,R.num("0")) then
do return "" end
end
local v1067 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1064,R.bin("+",v1066,R.call(P["len"],v1065)),R.call(P["len"],v1064))
local v1068 = R.call(v1041,v1067,R.num("61"),R.num("1"))
if R.bin("<",v1068,R.num("0")) then
do return "" end
end
do return R.call(v1053,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1067,R.bin("+",v1068,R.num("1")),R.call(P["len"],v1067))) end

end
return R.None
end end
error("no matching clause for proj_attr") end)
v1026["proj_attr"] = v1063
local v1069
v1069 = R.fn("parse_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1070 = R.patternArg(A,K,0,"src")

do
local v1071 = ""
local v1072 = R.list()
local v1073 = R.list()
local v1074 = R.list()
local v1075 = ""
for v1076 in R.iter(R.call(v1034,v1070)) do
if true then
local v1077 = v1076

local v1078 = R.call(v1030,v1077)
if R.bin("==",R.call(P["len"],v1078),R.num("0")) then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1078,R.num("1"),R.num("1")),"#") then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1078,R.num("1"),R.num("1")),"[") then
local v1079 = R.call(v1041,v1078,R.num("93"),R.num("2"))
if R.bin(">",v1079,R.num("0")) then
v1075 = R.assign(v1075,R.call(v1030,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1078,R.num("2"),R.bin("-",v1079,R.num("1")))))
end
elseif R.call(v1027,v1078,"module") then
local v1080 = R.call(v1041,v1078,R.num("61"),R.num("1"))
if R.bin(">",v1080,R.num("0")) then
v1071 = R.assign(v1071,R.call(v1053,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1078,R.bin("+",v1080,R.num("1")),R.call(P["len"],v1078))))
end
elseif R.bin("==",v1075,"dependencies") then
local v1081 = R.call(v1041,v1078,R.num("61"),R.num("1"))
if R.bin(">",v1081,R.num("0")) then
local v1082 = R.call(v1030,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1078,R.num("1"),R.bin("-",v1081,R.num("1"))))
local v1083 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1078,R.bin("+",v1081,R.num("1")),R.call(P["len"],v1078))
R.call(P["push_back"],v1072,R.list(v1082,R.call(v1063,v1083,"git"),R.call(v1063,v1083,"version"),R.call(v1063,v1083,"kind"),R.call(v1063,v1083,"entry")))
end
elseif R.bin("==",v1075,"replace") then
local v1084 = R.call(v1041,v1078,R.num("61"),R.num("1"))
if R.bin(">",v1084,R.num("0")) then
local v1085 = R.call(v1053,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1078,R.num("1"),R.bin("-",v1084,R.num("1"))))
local v1086 = R.call(v1053,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1078,R.bin("+",v1084,R.num("1")),R.call(P["len"],v1078)))
R.call(P["push_back"],v1073,R.list(v1085,v1086))
end
elseif R.bin("==",v1075,"workspace") then
if R.call(v1027,v1078,"members") then
local v1087 = R.call(v1041,v1078,R.num("61"),R.num("1"))
if R.bin(">",v1087,R.num("0")) then
for v1088 in R.iter(R.call(v1057,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1078,R.bin("+",v1087,R.num("1")),R.call(P["len"],v1078)))) do
if true then
local v1089 = v1088

R.call(P["push_back"],v1074,v1089)
end end
end
end
end
end end
do return R.list(v1071,v1072,v1073,v1074) end

end
return R.None
end end
error("no matching clause for parse_manifest") end)
v1026["parse_manifest"] = v1069
local v1090
v1090 = R.fn("project_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1091 = R.patternArg(A,K,0,"root")

do
local v1092 = R.call(P["read_file"],R.bin("+",v1091,"/simp.toml"))
if R.call(P["is_err"],v1092) then
do return R.list() end
end
do return R.call(v1069,R.call(P["unwrap"],v1092)) end

end
return R.None
end end
error("no matching clause for project_manifest") end)
v1026["project_manifest"] = v1090
local v1093
v1093 = R.fn("project_is_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"path"},false,false) then
local v1094 = R.patternArg(A,K,0,"path")

do
do return (not R.call(P["is_err"],R.call(P["read_file"],R.bin("+",v1094,"/simp.toml")))) end

end
return R.None
end end
error("no matching clause for project_is_dir") end)
v1026["project_is_dir"] = v1093
local v1095
v1095 = R.fn("project_entry_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1096 = R.patternArg(A,K,0,"root")

do
local v1097 = R.call(P["read_file"],R.bin("+",v1096,"/src/main.simp"))
local v1098 = R.call(P["read_file"],R.bin("+",v1096,"/src/lib.simp"))
if (not R.call(P["is_err"],v1097)) then
if (not R.call(P["is_err"],v1098)) then
do return R.bin("+",R.bin("+",R.call(P["unwrap"],v1098),"\n"),R.call(P["unwrap"],v1097)) end
end
do return R.call(P["unwrap"],v1097) end
end
if (not R.call(P["is_err"],v1098)) then
do return R.call(P["unwrap"],v1098) end
end
R.call(v49["fail"],"project has neither src/main.simp nor src/lib.simp")
do return "" end

end
return R.None
end end
error("no matching clause for project_entry_source") end)
v1026["project_entry_source"] = v1095
local v1099
v1099 = R.fn("project_lookup_local",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"local_dirs","repo"},false,false) then
local v1100 = R.patternArg(A,K,0,"local_dirs")
local v1101 = R.patternArg(A,K,1,"repo")

do
local v1102 = R.bin("-",R.call(P["len"],v1100),R.num("1"))
while R.bin(">=",v1102,R.num("0")) do
if R.bin("==",R.get(R.get(v1100,v1102),R.num("0")),v1101) then
do return R.get(R.get(v1100,v1102),R.num("1")) end
end
v1102 = R.assign(v1102,R.bin("-",v1102,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for project_lookup_local") end)
v1026["project_lookup_local"] = v1099
local v1103
v1103 = R.fn("project_parse_units",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dir","ctx"},false,false) then
local v1104 = R.patternArg(A,K,0,"src")
local v1105 = R.patternArg(A,K,1,"dir")
local v1106 = R.patternArg(A,K,2,"ctx")

do
local v1107 = R.call(v1["lex"],v1104)
local v1108 = R.list(v1107,R.num("0"),false,R.list())
local v1109 = R.call(v49["parse_program"],v1108)
R.call(v286["resolve_uses"],v1109,v1105,v1106)
do return v1109 end

end
return R.None
end end
error("no matching clause for project_parse_units") end)
v1026["project_parse_units"] = v1103
local v1110
v1110 = R.fn("project_load_packages",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","ctx"},false,false) then
local v1111 = R.patternArg(A,K,0,"root")
local v1112 = R.patternArg(A,K,1,"manifest")
local v1113 = R.patternArg(A,K,2,"ctx")

do
local v1114 = R.list()
for v1115 in R.iter(R.get(v1112,R.num("3"))) do
if true then
local v1116 = v1115

local v1117 = R.bin("+",R.bin("+",v1111,"/"),v1116)
local v1118 = R.call(v1090,v1117)
if (R.bin(">",R.call(P["len"],v1118),R.num("0")) and R.bin("!=",R.get(v1118,R.num("0")),"")) then
R.call(P["push_back"],v1114,R.list(R.get(v1118,R.num("0")),v1117))
end
end end
for v1119 in R.iter(R.get(v1112,R.num("2"))) do
if true then
local v1120 = v1119

R.call(P["push_back"],v1114,R.list(R.get(v1120,R.num("0")),R.bin("+",R.bin("+",v1111,"/"),R.get(v1120,R.num("1")))))
end end
local v1121 = R.list()
for v1122 in R.iter(R.get(v1112,R.num("1"))) do
if true then
local v1123 = v1122

local v1124 = R.get(v1123,R.num("0"))
local v1125 = R.get(v1123,R.num("1"))
local v1126 = R.get(v1123,R.num("3"))
if (R.bin("==",v1126,"lua") or R.bin("==",v1126,"c")) then
R.call(v49["fail"],R.bin("+",R.bin("+","dependency ",v1124)," requires foreign build support"))
end
local v1127 = R.call(v1099,v1114,v1125)
if R.bin("==",v1127,"") then
R.call(v49["fail"],R.bin("+",R.bin("+","dependency ",v1125)," is not available locally"))
end
local v1128 = R.call(P["read_file"],R.bin("+",v1127,"/src/lib.simp"))
if R.call(P["is_err"],v1128) then
R.call(v49["fail"],R.bin("+",R.bin("+","missing package source ",v1127),"/src/lib.simp"))
end
R.call(P["push_back"],R.get(v1113,R.num("14")),v1124)
R.call(P["push_back"],v1121,R.list(v1124,R.bin("+",v1127,"/src"),R.call(P["unwrap"],v1128)))
end end
for v1129 in R.iter(v1121) do
if true then
local v1130 = v1129

local v1131 = R.call(v1103,R.get(v1130,R.num("2")),R.get(v1130,R.num("1")),v1113)
R.call(P["push_back"],R.get(v1113,R.num("3")),R.list(R.get(v1130,R.num("0")),v1131))
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_load_packages") end)
v1026["project_load_packages"] = v1110
local v1132
v1132 = R.fn("new_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list(R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(R.num("0")),R.list(),R.list(),R.list()) end

end
return R.None
end end
error("no matching clause for new_ctx") end)
local v1133
v1133 = R.fn("compile_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v1134 = R.patternArg(A,K,0,"input")
local v1135 = R.patternArg(A,K,1,"output")

do
local v1136 = R.call(P["read_file"],v1134)
if R.call(P["is_err"],v1136) then
R.call(v49["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v1134),": "),R.call(R["str"],R.call(P["unwrap_err"],v1136))))
end
local v1137 = R.call(P["unwrap"],v1136)
local v1138 = R.call(v1["lex"],v1137)
local v1139 = R.list(v1138,R.num("0"),false,R.list())
local v1140 = R.call(v49["parse_program"],v1139)
local v1141 = R.call(v1132)
R.call(v286["resolve_uses"],v1140,R.call(P["path_dirname"],v1134),v1141)
local v1142 = R.call(v471["gen_program"],v1140,v1141)
R.call(P["unwrap"],R.call(P["write_file"],v1135,R.bin("+",R.bin("+",R.bin("+",R.call(v1024["runtime_bundle"]),"\n"),v1142),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_file") end)
local v1143
v1143 = R.fn("compile_project",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output"},false,false) then
local v1144 = R.patternArg(A,K,0,"root")
local v1145 = R.patternArg(A,K,1,"output")

do
local v1146 = R.call(v1026["project_manifest"],v1144)
if R.bin("==",R.call(P["len"],v1146),R.num("0")) then
R.call(v49["fail"],R.bin("+","not a Simp project: ",v1144))
end
local v1147 = R.call(v1026["project_entry_source"],v1144)
local v1148 = R.call(v1["lex"],v1147)
local v1149 = R.list(v1148,R.num("0"),false,R.list())
local v1150 = R.call(v49["parse_program"],v1149)
local v1151 = R.call(v1132)
R.call(v1026["project_load_packages"],v1144,v1146,v1151)
R.call(v286["resolve_uses"],v1150,R.bin("+",v1144,"/src"),v1151)
local v1152 = R.call(v471["gen_program"],v1150,v1151)
R.call(P["unwrap"],R.call(P["write_file"],v1145,R.bin("+",R.bin("+",R.bin("+",R.call(v1024["runtime_bundle"]),"\n"),v1152),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_project") end)
local v1153
v1153 = R.fn("compile_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v1154 = R.patternArg(A,K,0,"input")
local v1155 = R.patternArg(A,K,1,"output")

do
if R.call(v1026["project_is_dir"],v1154) then
R.call(v1143,v1154,v1155)
else
R.call(v1133,v1154,v1155)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_input") end)
local v1156
v1156 = R.fn("output_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v1157 = R.patternArg(A,K,0,"input")

do
if (R.bin(">=",R.call(P["len"],v1157),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1157,R.bin("-",R.call(P["len"],v1157),R.num("4")),R.call(P["len"],v1157)),".simp")) then
do return R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1157,R.num("1"),R.bin("-",R.call(P["len"],v1157),R.num("5"))),".lua") end
end
if R.call(v1026["project_is_dir"],v1157) then
do return R.bin("+",v1157,"/main.lua") end
end
do return R.bin("+",v1157,".lua") end

end
return R.None
end end
error("no matching clause for output_name") end)
local v1158
v1158 = R.fn("check_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v1159 = R.patternArg(A,K,0,"input")

do
if R.call(v1026["project_is_dir"],v1159) then
local v1160 = R.call(v1026["project_manifest"],v1159)
local v1161 = R.call(v1026["project_entry_source"],v1159)
local v1162 = R.call(v1["lex"],v1161)
local v1163 = R.list(v1162,R.num("0"),false,R.list())
local v1164 = R.call(v49["parse_program"],v1163)
local v1165 = R.call(v1132)
R.call(v1026["project_load_packages"],v1159,v1160,v1165)
R.call(v286["resolve_uses"],v1164,R.bin("+",v1159,"/src"),v1165)
R.call(v471["gen_program"],v1164,v1165)
else
local v1166 = R.call(P["read_file"],v1159)
if R.call(P["is_err"],v1166) then
R.call(v49["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v1159),": "),R.call(R["str"],R.call(P["unwrap_err"],v1166))))
end
local v1167 = R.call(v1["lex"],R.call(P["unwrap"],v1166))
local v1168 = R.list(v1167,R.num("0"),false,R.list())
local v1169 = R.call(v49["parse_program"],v1168)
local v1170 = R.call(v1132)
R.call(v286["resolve_uses"],v1169,R.call(P["path_dirname"],v1159),v1170)
R.call(v471["gen_program"],v1169,v1170)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_input") end)
local v1171
v1171 = R.fn("run_build_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v1172 = R.patternArg(A,K,0,"args")

do
local v1173 = ""
local v1174 = R.list()
local v1175 = R.num("0")
while R.bin("<",v1175,R.call(P["len"],v1172)) do
local v1176 = R.get(v1172,v1175)
if (R.bin("==",v1176,"-o") or R.bin("==",v1176,"--output")) then
if R.bin(">=",R.bin("+",v1175,R.num("1")),R.call(P["len"],v1172)) then
R.call(v49["fail"],R.bin("+","missing output path after ",v1176))
end
v1173 = R.assign(v1173,R.get(v1172,R.bin("+",v1175,R.num("1"))))
v1175 = R.assign(v1175,R.bin("+",v1175,R.num("2")))
elseif (R.bin("==",v1176,"--bundle") or R.bin("==",v1176,"--locked")) then
v1175 = R.assign(v1175,R.bin("+",v1175,R.num("1")))
elseif (R.bin(">",R.call(P["len"],v1176),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1176,R.num("1"),R.num("2")),"--")) then
v1175 = R.assign(v1175,R.bin("+",v1175,R.num("1")))
else
R.call(P["push_back"],v1174,v1176)
v1175 = R.assign(v1175,R.bin("+",v1175,R.num("1")))
end
end
local v1177 = "."
if R.bin(">",R.call(P["len"],v1174),R.num("1")) then
R.call(v49["fail"],"usage: simpc build [--bundle] [-o OUTPUT] [INPUT]")
end
if R.bin("==",R.call(P["len"],v1174),R.num("1")) then
v1177 = R.assign(v1177,R.get(v1174,R.num("0")))
end
if R.bin("==",v1173,"") then
v1173 = R.assign(v1173,R.call(v1156,v1177))
end
R.call(v1153,v1177,v1173)
do return R["None"] end

end
return R.None
end end
error("no matching clause for run_build_cli") end)
local v1178
v1178 = R.fn("main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v1179 = R.call(P["cli_args"])
if R.bin("==",R.call(P["len"],v1179),R.num("0")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua | simpc build [-o OUTPUT] [INPUT] | simpc check [INPUT]")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
if R.bin("==",R.get(v1179,R.num("0")),"build") then
R.call(v1171,R.dot(v1179,"slice",P["slice"],R.num("1"),R.call(P["len"],v1179)))
do return R["None"] end
end
if R.bin("==",R.get(v1179,R.num("0")),"check") then
local v1180 = "."
if R.bin(">",R.call(P["len"],v1179),R.num("1")) then
v1180 = R.assign(v1180,R.get(v1179,R.num("1")))
end
R.call(v1158,v1180)
do return R["None"] end
end
if R.bin("==",R.get(v1179,R.num("0")),"-o") then
if R.bin("<",R.call(P["len"],v1179),R.num("3")) then
R.call(v49["fail"],"usage: simpc -o OUTPUT INPUT")
end
R.call(v1153,R.get(v1179,R.num("2")),R.get(v1179,R.num("1")))
do return R["None"] end
end
if R.bin("<",R.call(P["len"],v1179),R.num("2")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
R.call(v1153,R.get(v1179,R.num("0")),R.get(v1179,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for main") end)
R.call(v1178)

end
