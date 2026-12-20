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
local v23 = {__module=true}
do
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
v24 = R.fn("macro_fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v59 = R.patternArg(A,K,0,"msg")

do
R.call(R["print"],R.bin("+","simpc: ",v59))
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for macro_fail") end)
v23["macro_fail"] = v24
v25 = R.fn("m_startswith",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v60 = R.patternArg(A,K,0,"s")
local v61 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v60),R.call(P["len"],v61)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v60,R.num("1"),R.call(P["len"],v61)),v61)) end

end
return R.None
end end
error("no matching clause for m_startswith") end)
v23["m_startswith"] = v25
v26 = R.fn("m_endswith",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","suffix"},false,false) then
local v62 = R.patternArg(A,K,0,"s")
local v63 = R.patternArg(A,K,1,"suffix")

do
do return (R.bin(">=",R.call(P["len"],v62),R.call(P["len"],v63)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v62,R.bin("+",R.bin("-",R.call(P["len"],v62),R.call(P["len"],v63)),R.num("1")),R.call(P["len"],v62)),v63)) end

end
return R.None
end end
error("no matching clause for m_endswith") end)
v23["m_endswith"] = v26
v27 = R.fn("m_trim",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v64 = R.patternArg(A,K,0,"s")

do
local v65 = R.num("1")
local v66 = R.call(P["len"],v64)
while (R.bin("<=",v65,v66) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v64,v65),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v64,v65),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v64,v65),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v64,v65),R.num("10")))) do
v65 = R.assign(v65,R.bin("+",v65,R.num("1")))
end
while (R.bin(">=",v66,v65) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v64,v66),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v64,v66),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v64,v66),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v64,v66),R.num("10")))) do
v66 = R.assign(v66,R.bin("-",v66,R.num("1")))
end
if R.bin("<",v66,v65) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v64,v65,v66) end

end
return R.None
end end
error("no matching clause for m_trim") end)
v23["m_trim"] = v27
v28 = R.fn("m_indent",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v67 = R.patternArg(A,K,0,"s")

do
local v68 = R.num("1")
local v69 = R.call(P["len"],v67)
while (R.bin("<=",v68,v69) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v67,v68),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v67,v68),R.num("9")))) do
v68 = R.assign(v68,R.bin("+",v68,R.num("1")))
end
if R.bin("==",v68,R.num("1")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v67,R.num("1"),R.bin("-",v68,R.num("1"))) end

end
return R.None
end end
error("no matching clause for m_indent") end)
v23["m_indent"] = v28
v29 = R.fn("m_find_char",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","target","from"},false,false) then
local v70 = R.patternArg(A,K,0,"s")
local v71 = R.patternArg(A,K,1,"target")
local v72 = R.patternArg(A,K,2,"from")

do
local v73 = v72
local v74 = R.call(P["len"],v70)
while R.bin("<=",v73,v74) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v70,v73),v71) then
do return v73 end
end
v73 = R.assign(v73,R.bin("+",v73,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for m_find_char") end)
v23["m_find_char"] = v29
v30 = R.fn("m_find_sub",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","needle","from"},false,false) then
local v75 = R.patternArg(A,K,0,"s")
local v76 = R.patternArg(A,K,1,"needle")
local v77 = R.patternArg(A,K,2,"from")

do
local v78 = R.call(P["len"],v75)
local v79 = R.call(P["len"],v76)
if R.bin("==",v79,R.num("0")) then
do return v77 end
end
local v80 = v77
while R.bin("<=",R.bin("-",R.bin("+",v80,v79),R.num("1")),v78) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v75,v80,R.bin("-",R.bin("+",v80,v79),R.num("1"))),v76) then
do return v80 end
end
v80 = R.assign(v80,R.bin("+",v80,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for m_find_sub") end)
v23["m_find_sub"] = v30
v31 = R.fn("m_split_lines",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v81 = R.patternArg(A,K,0,"src")

do
local v82 = R.list()
local v83 = R.num("1")
local v84 = R.num("1")
local v85 = R.call(P["len"],v81)
while R.bin("<=",v84,v85) do
local v86 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v81,v84)
if (R.bin("==",v86,R.num("10")) or R.bin("==",v86,R.num("13"))) then
R.call(P["push_back"],v82,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v81,v83,R.bin("-",v84,R.num("1"))))
if ((R.bin("==",v86,R.num("13")) and R.bin("<=",R.bin("+",v84,R.num("1")),v85)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v81,R.bin("+",v84,R.num("1"))),R.num("10"))) then
v84 = R.assign(v84,R.bin("+",v84,R.num("1")))
end
v83 = R.assign(v83,R.bin("+",v84,R.num("1")))
end
v84 = R.assign(v84,R.bin("+",v84,R.num("1")))
end
if (R.bin("<=",v83,v85) or R.bin("==",v85,R.num("0"))) then
R.call(P["push_back"],v82,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v81,v83,v85))
end
do return v82 end

end
return R.None
end end
error("no matching clause for m_split_lines") end)
v23["m_split_lines"] = v31
v32 = R.fn("m_is_word_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v87 = R.patternArg(A,K,0,"c")

do
do return ((((R.bin(">=",v87,R.num("65")) and R.bin("<=",v87,R.num("90"))) or (R.bin(">=",v87,R.num("97")) and R.bin("<=",v87,R.num("122")))) or R.bin("==",v87,R.num("95"))) or R.bin(">=",v87,R.num("128"))) end

end
return R.None
end end
error("no matching clause for m_is_word_start") end)
v23["m_is_word_start"] = v32
v33 = R.fn("m_is_word_char",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v88 = R.patternArg(A,K,0,"c")

do
do return (R.call(v32,v88) or (R.bin(">=",v88,R.num("48")) and R.bin("<=",v88,R.num("57")))) end

end
return R.None
end end
error("no matching clause for m_is_word_char") end)
v23["m_is_word_char"] = v33
v34 = R.fn("m_word_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","i"},false,false) then
local v89 = R.patternArg(A,K,0,"s")
local v90 = R.patternArg(A,K,1,"i")

do
local v91 = R.list()
while (R.bin("<=",v90,R.call(P["len"],v89)) and R.call(v33,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v89,v90))) do
R.call(P["push_back"],v91,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v89,v90,v90))
v90 = R.assign(v90,R.bin("+",v90,R.num("1")))
end
do return R.call(P["join"],v91,"") end

end
return R.None
end end
error("no matching clause for m_word_at") end)
v23["m_word_at"] = v34
v35 = R.fn("m_parse_header",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line"},false,false) then
local v92 = R.patternArg(A,K,0,"line")

do
local v93 = R.call(v27,v92)
if ((not R.call(v25,v93,"macro ")) and (not R.call(v25,v93,"macro\\t"))) then
do return R.list() end
end
local v94 = R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v93,R.num("6"),R.call(P["len"],v93)))
if R.bin("==",R.call(P["len"],v94),R.num("0")) then
do return R.list() end
end
local v95 = R.num("1")
while (R.bin("<=",v95,R.call(P["len"],v94)) and R.call(v33,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v94,v95))) do
v95 = R.assign(v95,R.bin("+",v95,R.num("1")))
end
local v96 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v94,R.num("1"),R.bin("-",v95,R.num("1")))
if R.bin("==",R.call(P["len"],v96),R.num("0")) then
do return R.list() end
end
while (R.bin("<=",v95,R.call(P["len"],v94)) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v94,v95),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v94,v95),R.num("9")))) do
v95 = R.assign(v95,R.bin("+",v95,R.num("1")))
end
if (R.bin(">",v95,R.call(P["len"],v94)) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v94,v95),R.num("40"))) then
do return R.list() end
end
local v97 = R.call(v29,v94,R.num("41"),R.bin("+",v95,R.num("1")))
if R.bin("<",v97,R.num("0")) then
do return R.list() end
end
local v98 = R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v94,R.bin("+",v97,R.num("1")),R.call(P["len"],v94)))
if R.bin("!=",v98,"=") then
do return R.list() end
end
local v99 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v94,R.bin("+",v95,R.num("1")),R.bin("-",v97,R.num("1")))
local v100 = R.list()
local v101 = ""
if R.bin("!=",R.call(v27,v99),"") then
local v102 = R.num("1")
local v103 = R.call(P["len"],v99)
local v104 = R.num("1")
while R.bin("<=",v104,v103) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v99,v104),R.num("44")) then
local v105 = R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v99,v102,R.bin("-",v104,R.num("1"))))
if R.call(v25,v105,"*") then
v101 = R.assign(v101,R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v105,R.num("2"),R.call(P["len"],v105))))
else
R.call(P["push_back"],v100,v105)
end
v102 = R.assign(v102,R.bin("+",v104,R.num("1")))
end
v104 = R.assign(v104,R.bin("+",v104,R.num("1")))
end
local v106 = R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v99,v102,v103))
if R.bin("!=",v106,"") then
if R.call(v25,v106,"*") then
v101 = R.assign(v101,R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v106,R.num("2"),R.call(P["len"],v106))))
else
R.call(P["push_back"],v100,v106)
end
end
end
do return R.list(v96,v100,v101) end

end
return R.None
end end
error("no matching clause for m_parse_header") end)
v23["m_parse_header"] = v35
v36 = R.fn("m_find_macro",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"defs","name"},false,false) then
local v107 = R.patternArg(A,K,0,"defs")
local v108 = R.patternArg(A,K,1,"name")

do
for v109 in R.iter(v107) do
if true then
local v110 = v109

if R.bin("==",R.get(v110,R.num("0")),v108) then
do return v110 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for m_find_macro") end)
v23["m_find_macro"] = v36
v37 = R.fn("m_collect",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v111 = R.patternArg(A,K,0,"src")

do
local v112 = R.call(v31,v111)
local v113 = R.list()
local v114 = R.list()
local v115 = R.num("0")
while R.bin("<",v115,R.call(P["len"],v112)) do
local v116 = R.list()
if (R.call(v25,R.call(v27,R.get(v112,v115)),"macro ") or R.call(v25,R.call(v27,R.get(v112,v115)),"macro\\t")) then
v116 = R.assign(v116,R.call(v35,R.get(v112,v115)))
if R.bin("==",R.call(P["len"],v116),R.num("0")) then
R.call(v24,"invalid mac definition")
end
end
if R.bin("==",R.call(P["len"],v116),R.num("0")) then
R.call(P["push_back"],v114,R.get(v112,v115))
v115 = R.assign(v115,R.bin("+",v115,R.num("1")))
else
local v117 = R.call(v28,R.get(v112,v115))
local v118 = ""
local v119 = R.list()
v115 = R.assign(v115,R.bin("+",v115,R.num("1")))
while R.bin("<",v115,R.call(P["len"],v112)) do
local v120 = R.get(v112,v115)
local v121 = R.call(v27,v120)
if R.bin("==",v121,"") then
R.call(P["push_back"],v119,"")
v115 = R.assign(v115,R.bin("+",v115,R.num("1")))
else
local v122 = R.call(v28,v120)
if R.bin("<=",R.call(P["len"],v122),R.call(P["len"],v117)) then
break
end
if R.bin("==",v118,"") then
v118 = R.assign(v118,v122)
end
if (not R.call(v25,v122,v118)) then
R.call(v24,"inconsistent mac indentation")
end
R.call(P["push_back"],v119,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v120,R.bin("+",R.call(P["len"],v118),R.num("1")),R.call(P["len"],v120)))
v115 = R.assign(v115,R.bin("+",v115,R.num("1")))
end
end
R.call(v38,v119)
if R.bin("==",R.call(P["len"],v119),R.num("0")) then
R.call(v24,"expected indented mac body")
end
R.call(P["push_back"],v113,R.list(R.get(v116,R.num("0")),R.get(v116,R.num("1")),R.get(v116,R.num("2")),v119))
R.call(P["push_back"],v114,"")
end
end
do return R.list(v113,R.call(P["join"],v114,"\n")) end

end
return R.None
end end
error("no matching clause for m_collect") end)
v23["m_collect"] = v37
v38 = R.fn("remove_trailing_empty",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v123 = R.patternArg(A,K,0,"items")

do
while (R.bin(">",R.call(P["len"],v123),R.num("0")) and R.bin("==",R.call(v27,R.get(v123,R.bin("-",R.call(P["len"],v123),R.num("1")))),"")) do
R.call(P["remove"],v123,R.bin("-",R.call(P["len"],v123),R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for remove_trailing_empty") end)
v23["remove_trailing_empty"] = v38
v39 = R.fn("m_env_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"env","name"},false,false) then
local v124 = R.patternArg(A,K,0,"env")
local v125 = R.patternArg(A,K,1,"name")

do
local v126 = R.bin("-",R.call(P["len"],v124),R.num("1"))
while R.bin(">=",v126,R.num("0")) do
if R.bin("==",R.get(R.get(v124,v126),R.num("0")),v125) then
do return R.get(R.get(v124,v126),R.num("1")) end
end
v126 = R.assign(v126,R.bin("-",v126,R.num("1")))
end
do return R.list() end

end
return R.None
end end
error("no matching clause for m_env_get") end)
v23["m_env_get"] = v39
v40 = R.fn("m_env_set",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"env","name","value"},false,false) then
local v127 = R.patternArg(A,K,0,"env")
local v128 = R.patternArg(A,K,1,"name")
local v129 = R.patternArg(A,K,2,"value")

do
local v130 = R.list()
for v131 in R.iter(v127) do
if true then
local v132 = v131

R.call(P["push_back"],v130,v132)
end end
R.call(P["push_back"],v130,R.list(v128,v129))
do return v130 end

end
return R.None
end end
error("no matching clause for m_env_set") end)
v23["m_env_set"] = v40
v41 = R.fn("m_bool",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"b"},false,false) then
local v133 = R.patternArg(A,K,0,"b")

do
if v133 then
do return R.list("str","true") end
end
do return R.list("str","false") end

end
return R.None
end end
error("no matching clause for m_bool") end)
v23["m_bool"] = v41
v42 = R.fn("m_truth",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"v"},false,false) then
local v134 = R.patternArg(A,K,0,"v")

do
if R.bin("==",R.call(P["len"],v134),R.num("0")) then
do return false end
end
if R.bin("==",R.get(v134,R.num("0")),"list") then
do return R.bin(">",R.call(P["len"],R.get(v134,R.num("1"))),R.num("0")) end
end
local v135 = R.get(v134,R.num("1"))
do return (((R.bin("!=",v135,"") and R.bin("!=",v135,"false")) and R.bin("!=",v135,"nil")) and R.bin("!=",v135,"0")) end

end
return R.None
end end
error("no matching clause for m_truth") end)
v23["m_truth"] = v42
v43 = R.fn("m_repr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"v"},false,false) then
local v136 = R.patternArg(A,K,0,"v")

do
if R.bin("==",R.call(P["len"],v136),R.num("0")) then
do return "" end
end
if R.bin("==",R.get(v136,R.num("0")),"list") then
do return R.call(P["join"],R.get(v136,R.num("1")),",") end
end
do return R.get(v136,R.num("1")) end

end
return R.None
end end
error("no matching clause for m_repr") end)
v23["m_repr"] = v43
v44 = R.fn("m_skip_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","i","quote"},false,false) then
local v137 = R.patternArg(A,K,0,"s")
local v138 = R.patternArg(A,K,1,"i")
local v139 = R.patternArg(A,K,2,"quote")

do
local v140 = R.call(P["len"],v137)
local v141 = R.bin("+",v138,R.num("1"))
while R.bin("<=",v141,v140) do
local v142 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v137,v141)
if (R.bin("==",v142,R.num("92")) and R.bin("!=",v139,R.num("96"))) then
v141 = R.assign(v141,R.bin("+",v141,R.num("2")))
elseif R.bin("==",v142,v139) then
do return R.bin("+",v141,R.num("1")) end
else
v141 = R.assign(v141,R.bin("+",v141,R.num("1")))
end
end
do return R.bin("+",v140,R.num("1")) end

end
return R.None
end end
error("no matching clause for m_skip_string") end)
v23["m_skip_string"] = v44
v45 = R.fn("m_find_op",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","op","word"},false,false) then
local v143 = R.patternArg(A,K,0,"s")
local v144 = R.patternArg(A,K,1,"op")
local v145 = R.patternArg(A,K,2,"word")

do
local v146 = R.num("1")
local v147 = R.call(P["len"],v143)
local v148 = R.num("0")
while R.bin("<=",v146,v147) do
local v149 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v143,v146)
if ((R.bin("==",v149,R.num("34")) or R.bin("==",v149,R.num("39"))) or R.bin("==",v149,R.num("96"))) then
v146 = R.assign(v146,R.call(v44,v143,v146,v149))
elseif ((R.bin("==",v149,R.num("40")) or R.bin("==",v149,R.num("91"))) or R.bin("==",v149,R.num("123"))) then
v148 = R.assign(v148,R.bin("+",v148,R.num("1")))
v146 = R.assign(v146,R.bin("+",v146,R.num("1")))
elseif ((R.bin("==",v149,R.num("41")) or R.bin("==",v149,R.num("93"))) or R.bin("==",v149,R.num("125"))) then
v148 = R.assign(v148,R.bin("-",v148,R.num("1")))
v146 = R.assign(v146,R.bin("+",v146,R.num("1")))
elseif (R.bin("==",v148,R.num("0")) and R.call(v25,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v143,v146,v147),v144)) then
local v150 = true
if v145 then
local v151 = (R.bin("==",v146,R.num("1")) or (not R.call(v33,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v143,R.bin("-",v146,R.num("1"))))))
local v152 = R.bin("+",v146,R.call(P["len"],v144))
local v153 = (R.bin(">",v152,v147) or (not R.call(v33,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v143,v152))))
v150 = R.assign(v150,(v151 and v153))
end
if v150 then
do return v146 end
end
v146 = R.assign(v146,R.bin("+",v146,R.num("1")))
else
v146 = R.assign(v146,R.bin("+",v146,R.num("1")))
end
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for m_find_op") end)
v23["m_find_op"] = v45
v46 = R.fn("m_split_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v154 = R.patternArg(A,K,0,"s")

do
local v155 = R.list()
local v156 = R.num("1")
local v157 = R.num("0")
local v158 = R.num("1")
local v159 = R.call(P["len"],v154)
while R.bin("<=",v158,v159) do
local v160 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v154,v158)
if ((R.bin("==",v160,R.num("34")) or R.bin("==",v160,R.num("39"))) or R.bin("==",v160,R.num("96"))) then
v158 = R.assign(v158,R.call(v44,v154,v158,v160))
elseif ((R.bin("==",v160,R.num("40")) or R.bin("==",v160,R.num("91"))) or R.bin("==",v160,R.num("123"))) then
v157 = R.assign(v157,R.bin("+",v157,R.num("1")))
v158 = R.assign(v158,R.bin("+",v158,R.num("1")))
elseif ((R.bin("==",v160,R.num("41")) or R.bin("==",v160,R.num("93"))) or R.bin("==",v160,R.num("125"))) then
v157 = R.assign(v157,R.bin("-",v157,R.num("1")))
v158 = R.assign(v158,R.bin("+",v158,R.num("1")))
elseif (R.bin("==",v160,R.num("44")) and R.bin("==",v157,R.num("0"))) then
R.call(P["push_back"],v155,R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v154,v156,R.bin("-",v158,R.num("1")))))
v156 = R.assign(v156,R.bin("+",v158,R.num("1")))
v158 = R.assign(v158,R.bin("+",v158,R.num("1")))
else
v158 = R.assign(v158,R.bin("+",v158,R.num("1")))
end
end
local v161 = R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v154,v156,v159))
if R.bin("!=",v161,"") then
R.call(P["push_back"],v155,v161)
end
do return v155 end

end
return R.None
end end
error("no matching clause for m_split_list") end)
v23["m_split_list"] = v46
v47 = R.fn("m_unquote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v162 = R.patternArg(A,K,0,"s")

do
if R.bin(">=",R.call(P["len"],v162),R.num("2")) then
local v163 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v162,R.num("1"))
if ((R.bin("==",v163,R.num("34")) or R.bin("==",v163,R.num("39"))) or R.bin("==",v163,R.num("96"))) then
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v162,R.num("2"),R.bin("-",R.call(P["len"],v162),R.num("1"))) end
end
end
do return v162 end

end
return R.None
end end
error("no matching clause for m_unquote") end)
v23["m_unquote"] = v47
v48 = R.fn("m_eval",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"expr","env"},false,false) then
local v164 = R.patternArg(A,K,0,"expr")
local v165 = R.patternArg(A,K,1,"env")

do
local v166 = R.call(v27,v164)
local v167 = R.call(v45,v166,"||",false)
if R.bin("<",v167,R.num("0")) then
v167 = R.assign(v167,R.call(v45,v166," or ",true))
end
if R.bin(">",v167,R.num("0")) then
local v168 = R.call(v48,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.num("1"),R.bin("-",v167,R.num("1"))),v165)
if R.call(v42,v168) then
do return R.call(v41,true) end
end
local v169 = R.call(v48,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.bin("+",v167,R.num("2")),R.call(P["len"],v166)),v165)
do return R.call(v41,R.call(v42,v169)) end
end
v167 = R.assign(v167,R.call(v45,v166,"&&",false))
if R.bin("<",v167,R.num("0")) then
v167 = R.assign(v167,R.call(v45,v166," and ",true))
end
if R.bin(">",v167,R.num("0")) then
local v170 = R.call(v48,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.num("1"),R.bin("-",v167,R.num("1"))),v165)
if (not R.call(v42,v170)) then
do return R.call(v41,false) end
end
local v171 = R.call(v48,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.bin("+",v167,R.num("2")),R.call(P["len"],v166)),v165)
do return R.call(v41,R.call(v42,v171)) end
end
v167 = R.assign(v167,R.call(v45,v166,"==",false))
if R.bin(">",v167,R.num("0")) then
local v172 = R.call(v48,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.num("1"),R.bin("-",v167,R.num("1"))),v165)
local v173 = R.call(v48,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.bin("+",v167,R.num("2")),R.call(P["len"],v166)),v165)
do return R.call(v41,R.bin("==",R.call(v43,v172),R.call(v43,v173))) end
end
v167 = R.assign(v167,R.call(v45,v166,"!=",false))
if R.bin(">",v167,R.num("0")) then
local v174 = R.call(v48,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.num("1"),R.bin("-",v167,R.num("1"))),v165)
local v175 = R.call(v48,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.bin("+",v167,R.num("2")),R.call(P["len"],v166)),v165)
do return R.call(v41,R.bin("!=",R.call(v43,v174),R.call(v43,v175))) end
end
if R.call(v25,v166,"not ") then
do return R.call(v41,(not R.call(v42,R.call(v48,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.num("5"),R.call(P["len"],v166)),v165)))) end
end
if R.call(v25,v166,"!") then
do return R.call(v41,(not R.call(v42,R.call(v48,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.num("2"),R.call(P["len"],v166)),v165)))) end
end
if (R.bin(">=",R.call(P["len"],v166),R.num("2")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v166,R.num("1")),R.num("34"))) then
do return R.list("str",R.call(v47,v166)) end
end
if (R.bin(">=",R.call(P["len"],v166),R.num("2")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v166,R.num("1")),R.num("39"))) then
do return R.list("str",R.call(v47,v166)) end
end
if (R.bin(">=",R.call(P["len"],v166),R.num("2")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v166,R.num("1")),R.num("96"))) then
do return R.list("str",R.call(v47,v166)) end
end
if (R.call(v25,v166,"[") and R.call(v26,v166,"]")) then
local v176 = R.call(v46,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.num("2"),R.bin("-",R.call(P["len"],v166),R.num("1"))))
local v177 = R.list()
for v178 in R.iter(v176) do
if true then
local v179 = v178

R.call(P["push_back"],v177,R.call(v43,R.call(v48,v179,v165)))
end end
do return R.list("list",v177) end
end
if R.bin("==",v166,"true") then
do return R.call(v41,true) end
end
if ((R.bin("==",v166,"false") or R.bin("==",v166,"nil")) or R.bin("==",v166,"None")) then
do return R.call(v41,false) end
end
local v180 = R.call(v39,v165,v166)
if R.bin("==",R.call(P["len"],v180),R.num("0")) then
R.call(v24,R.bin("+","unknown template name ",v166))
end
do return v180 end

end
return R.None
end end
error("no matching clause for m_eval") end)
v23["m_eval"] = v48
v49 = R.fn("m_strip_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","start","stop","base"},false,false) then
local v181 = R.patternArg(A,K,0,"lines")
local v182 = R.patternArg(A,K,1,"start")
local v183 = R.patternArg(A,K,2,"stop")
local v184 = R.patternArg(A,K,3,"base")

do
local v185 = R.list()
local v186 = ""
for v187 in R.iter(R.call(P["range"],v182,v183)) do
if true then
local v188 = v187

local v189 = R.get(v181,v188)
if (R.bin("!=",R.call(v27,v189),"") and R.bin("==",v186,"")) then
v186 = R.assign(v186,R.call(v28,v189))
end
end end
local v190 = v182
while R.bin("<",v190,v183) do
local v191 = R.get(v181,v190)
if R.bin("==",R.call(v27,v191),"") then
R.call(P["push_back"],v185,"")
else
R.call(P["push_back"],v185,R.bin("+",v184,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v191,R.bin("+",R.call(P["len"],v186),R.num("1")),R.call(P["len"],v191))))
end
v190 = R.assign(v190,R.bin("+",v190,R.num("1")))
end
do return v185 end

end
return R.None
end end
error("no matching clause for m_strip_block") end)
v23["m_strip_block"] = v49
v50 = R.fn("m_subst_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line","env"},false,false) then
local v192 = R.patternArg(A,K,0,"line")
local v193 = R.patternArg(A,K,1,"env")

do
local v194 = R.list()
local v195 = R.num("1")
local v196 = R.call(P["len"],v192)
while R.bin("<=",v195,v196) do
local v197 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v192,v195)
if ((R.bin("==",v197,R.num("34")) or R.bin("==",v197,R.num("39"))) or R.bin("==",v197,R.num("96"))) then
local v198 = R.call(v44,v192,v195,v197)
R.call(P["push_back"],v194,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v192,v195,R.bin("-",v198,R.num("1"))))
v195 = R.assign(v195,v198)
elseif (R.bin("==",v197,R.num("35")) or ((R.bin("==",v197,R.num("47")) and R.bin("<",v195,v196)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v192,R.bin("+",v195,R.num("1"))),R.num("47")))) then
R.call(P["push_back"],v194,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v192,v195,v196))
v195 = R.assign(v195,R.bin("+",v196,R.num("1")))
elseif ((R.bin("==",v197,R.num("123")) and R.bin("<",v195,v196)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v192,R.bin("+",v195,R.num("1"))),R.num("123"))) then
local v199 = R.call(v30,v192,"}}",R.bin("+",v195,R.num("2")))
if R.bin("<",v199,R.num("0")) then
R.call(v24,"unterminated template placeholder")
end
local v200 = R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v192,R.bin("+",v195,R.num("2")),R.bin("-",v199,R.num("1"))))
local v201 = R.call(v48,v200,v193)
R.call(P["push_back"],v194,R.call(v43,v201))
v195 = R.assign(v195,R.bin("+",v199,R.num("2")))
else
R.call(P["push_back"],v194,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v192,v195,v195))
v195 = R.assign(v195,R.bin("+",v195,R.num("1")))
end
end
do return R.call(P["join"],v194,"") end

end
return R.None
end end
error("no matching clause for m_subst_line") end)
v23["m_subst_line"] = v50
v51 = R.fn("m_block_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","start","base"},false,false) then
local v202 = R.patternArg(A,K,0,"lines")
local v203 = R.patternArg(A,K,1,"start")
local v204 = R.patternArg(A,K,2,"base")

do
local v205 = v203
while R.bin("<",v205,R.call(P["len"],v202)) do
local v206 = R.get(v202,v205)
if R.bin("==",R.call(v27,v206),"") then
v205 = R.assign(v205,R.bin("+",v205,R.num("1")))
elseif R.bin(">",R.call(P["len"],R.call(v28,v206)),R.call(P["len"],v204)) then
v205 = R.assign(v205,R.bin("+",v205,R.num("1")))
else
break
end
end
do return v205 end

end
return R.None
end end
error("no matching clause for m_block_end") end)
v23["m_block_end"] = v51
v52 = R.fn("m_render",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","env","depth"},false,false) then
local v207 = R.patternArg(A,K,0,"lines")
local v208 = R.patternArg(A,K,1,"env")
local v209 = R.patternArg(A,K,2,"depth")

do
if R.bin(">",v209,R.num("64")) then
R.call(v24,"template nesting limit exceeded")
end
local v210 = R.list()
local v211 = R.num("0")
while R.bin("<",v211,R.call(P["len"],v207)) do
local v212 = R.get(v207,v211)
local v213 = R.call(v27,v212)
local v214 = R.call(v28,v212)
if (R.call(v25,v213,"{%") and R.call(v26,v213,"%}")) then
local v215 = R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v213,R.num("3"),R.bin("-",R.call(P["len"],v213),R.num("2"))))
if R.call(v25,v215,"if ") then
local v216 = R.call(v51,v207,R.bin("+",v211,R.num("1")),v214)
local v217 = R.call(v49,v207,R.bin("+",v211,R.num("1")),v216,v214)
local v218 = R.list()
if (R.bin("<",v216,R.call(P["len"],v207)) and R.call(v25,R.call(v27,R.get(v207,v216)),"{% else")) then
local v219 = R.call(v51,v207,R.bin("+",v216,R.num("1")),v214)
v218 = R.assign(v218,R.call(v49,v207,R.bin("+",v216,R.num("1")),v219,v214))
v216 = R.assign(v216,v219)
end
local v220 = R.call(v48,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v215,R.num("4"),R.call(P["len"],v215)),v208)
local v221 = R.list()
if R.call(v42,v220) then
v221 = R.assign(v221,v217)
else
v221 = R.assign(v221,v218)
end
for v222 in R.iter(R.call(v52,v221,v208,R.bin("+",v209,R.num("1")))) do
if true then
local v223 = v222

R.call(P["push_back"],v210,v223)
end end
v211 = R.assign(v211,v216)
elseif R.call(v25,v215,"for ") then
local v224 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v215,R.num("5"),R.call(P["len"],v215))
local v225 = R.call(v30,v224," in ",R.num("1"))
if R.bin("<",v225,R.num("1")) then
R.call(v24,"invalid for directive")
end
local v226 = R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v224,R.num("1"),R.bin("-",v225,R.num("1"))))
local v227 = R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v224,R.bin("+",v225,R.num("4")),R.call(P["len"],v224)))
local v228 = R.call(v51,v207,R.bin("+",v211,R.num("1")),v214)
local v229 = R.call(v49,v207,R.bin("+",v211,R.num("1")),v228,v214)
local v230 = R.call(v48,v227,v208)
if R.bin("!=",R.get(v230,R.num("0")),"list") then
R.call(v24,"for directive expects a list")
end
for v231 in R.iter(R.get(v230,R.num("1"))) do
if true then
local v232 = v231

local v233 = R.call(v40,v208,v226,R.list("str",v232))
for v234 in R.iter(R.call(v52,v229,v233,R.bin("+",v209,R.num("1")))) do
if true then
local v235 = v234

R.call(P["push_back"],v210,v235)
end end
end end
v211 = R.assign(v211,v228)
elseif R.call(v25,v215,"else") then
R.call(v24,"unexpected else directive")
else
R.call(v24,"invalid template directive")
end
else
R.call(P["push_back"],v210,R.call(v50,v212,v208))
v211 = R.assign(v211,R.bin("+",v211,R.num("1")))
end
end
do return v210 end

end
return R.None
end end
error("no matching clause for m_render") end)
v23["m_render"] = v52
v53 = R.fn("m_parse_call_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","open_at"},false,false) then
local v236 = R.patternArg(A,K,0,"src")
local v237 = R.patternArg(A,K,1,"open_at")

do
local v238 = R.call(P["len"],v236)
local v239 = R.list()
local v240 = R.bin("+",v237,R.num("1"))
local v241 = v240
local v242 = R.num("0")
while R.bin("<=",v241,v238) do
local v243 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v236,v241)
if ((R.bin("==",v243,R.num("34")) or R.bin("==",v243,R.num("39"))) or R.bin("==",v243,R.num("96"))) then
v241 = R.assign(v241,R.call(v44,v236,v241,v243))
elseif ((R.bin("==",v243,R.num("47")) and R.bin("<",v241,v238)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v236,R.bin("+",v241,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v241,v238) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v236,v241),R.num("10"))) do
v241 = R.assign(v241,R.bin("+",v241,R.num("1")))
end
elseif R.bin("==",v243,R.num("35")) then
while (R.bin("<=",v241,v238) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v236,v241),R.num("10"))) do
v241 = R.assign(v241,R.bin("+",v241,R.num("1")))
end
elseif ((R.bin("==",v243,R.num("40")) or R.bin("==",v243,R.num("91"))) or R.bin("==",v243,R.num("123"))) then
v242 = R.assign(v242,R.bin("+",v242,R.num("1")))
v241 = R.assign(v241,R.bin("+",v241,R.num("1")))
elseif ((R.bin("==",v243,R.num("41")) or R.bin("==",v243,R.num("93"))) or R.bin("==",v243,R.num("125"))) then
if R.bin("==",v242,R.num("0")) then
if R.bin("!=",v243,R.num("41")) then
R.call(v24,"mismatched mac argument delimiter")
end
local v244 = R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v236,v240,R.bin("-",v241,R.num("1"))))
if R.bin("!=",v244,"") then
R.call(P["push_back"],v239,v244)
end
do return R.list(v239,R.bin("+",v241,R.num("1"))) end
end
v242 = R.assign(v242,R.bin("-",v242,R.num("1")))
v241 = R.assign(v241,R.bin("+",v241,R.num("1")))
elseif (R.bin("==",v243,R.num("44")) and R.bin("==",v242,R.num("0"))) then
local v245 = R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v236,v240,R.bin("-",v241,R.num("1"))))
if R.bin("==",v245,"") then
R.call(v24,"empty mac argument")
end
R.call(P["push_back"],v239,v245)
v240 = R.assign(v240,R.bin("+",v241,R.num("1")))
v241 = R.assign(v241,R.bin("+",v241,R.num("1")))
else
v241 = R.assign(v241,R.bin("+",v241,R.num("1")))
end
end
R.call(v24,"unterminated mac call")
do return R.list(v239,R.bin("+",v238,R.num("1"))) end

end
return R.None
end end
error("no matching clause for m_parse_call_args") end)
v23["m_parse_call_args"] = v53
v54 = R.fn("m_line_indent_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","start"},false,false) then
local v246 = R.patternArg(A,K,0,"src")
local v247 = R.patternArg(A,K,1,"start")

do
local v248 = v247
while (R.bin(">",v248,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v246,R.bin("-",v248,R.num("1"))),R.num("10"))) do
v248 = R.assign(v248,R.bin("-",v248,R.num("1")))
end
local v249 = v248
while (R.bin("<",v249,v247) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v246,v249),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v246,v249),R.num("9")))) do
v249 = R.assign(v249,R.bin("+",v249,R.num("1")))
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v246,v248,R.bin("-",v249,R.num("1"))) end

end
return R.None
end end
error("no matching clause for m_line_indent_at") end)
v23["m_line_indent_at"] = v54
v55 = R.fn("m_render_call",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"mac","args"},false,false) then
local v250 = R.patternArg(A,K,0,"mac")
local v251 = R.patternArg(A,K,1,"args")

do
local v252 = R.get(v250,R.num("1"))
local v253 = R.get(v250,R.num("2"))
if (R.bin("<",R.call(P["len"],v251),R.call(P["len"],v252)) or (R.bin("==",v253,"") and R.bin("!=",R.call(P["len"],v251),R.call(P["len"],v252)))) then
R.call(v24,R.bin("+","wrong argument count for mac ",R.get(v250,R.num("0"))))
end
local v254 = R.list()
local v255 = R.num("0")
while R.bin("<",v255,R.call(P["len"],v252)) do
v254 = R.assign(v254,R.call(v40,v254,R.get(v252,v255),R.list("str",R.get(v251,v255))))
v255 = R.assign(v255,R.bin("+",v255,R.num("1")))
end
if R.bin("!=",v253,"") then
local v256 = R.list()
local v257 = R.call(P["len"],v252)
while R.bin("<",v257,R.call(P["len"],v251)) do
R.call(P["push_back"],v256,R.get(v251,v257))
v257 = R.assign(v257,R.bin("+",v257,R.num("1")))
end
v254 = R.assign(v254,R.call(v40,v254,v253,R.list("list",v256)))
end
local v258 = R.call(v52,R.get(v250,R.num("3")),v254,R.num("0"))
do return R.call(P["join"],v258,"\n") end

end
return R.None
end end
error("no matching clause for m_render_call") end)
v23["m_render_call"] = v55
v56 = R.fn("m_expand_calls",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","defs","depth"},false,false) then
local v259 = R.patternArg(A,K,0,"src")
local v260 = R.patternArg(A,K,1,"defs")
local v261 = R.patternArg(A,K,2,"depth")

do
if R.bin(">",v261,R.num("64")) then
R.call(v24,"mac recursion limit exceeded")
end
local v262 = R.list()
local v263 = R.num("1")
local v264 = R.call(P["len"],v259)
while R.bin("<=",v263,v264) do
local v265 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,v263)
if R.bin("==",v265,R.num("34")) then
if ((R.bin("<=",R.bin("+",v263,R.num("2")),v264) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v263,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v263,R.num("2"))),R.num("34"))) then
local v266 = R.bin("+",v263,R.num("3"))
while (R.bin("<=",R.bin("+",v266,R.num("2")),v264) and (not ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,v266),R.num("34")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v266,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v266,R.num("2"))),R.num("34"))))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,v266),R.num("92")) then
v266 = R.assign(v266,R.bin("+",v266,R.num("2")))
else
v266 = R.assign(v266,R.bin("+",v266,R.num("1")))
end
end
if R.bin("<=",R.bin("+",v266,R.num("2")),v264) then
v266 = R.assign(v266,R.bin("+",v266,R.num("3")))
end
R.call(P["push_back"],v262,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v259,v263,R.bin("-",v266,R.num("1"))))
v263 = R.assign(v263,v266)
else
local v267 = R.call(v44,v259,v263,R.num("34"))
R.call(P["push_back"],v262,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v259,v263,R.bin("-",v267,R.num("1"))))
v263 = R.assign(v263,v267)
end
elseif R.bin("==",v265,R.num("96")) then
local v268 = R.call(v44,v259,v263,R.num("96"))
R.call(P["push_back"],v262,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v259,v263,R.bin("-",v268,R.num("1"))))
v263 = R.assign(v263,v268)
elseif ((R.bin("==",v265,R.num("47")) and R.bin("<",v263,v264)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v263,R.num("1"))),R.num("47"))) then
local v269 = v263
while (R.bin("<=",v269,v264) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,v269),R.num("10"))) do
v269 = R.assign(v269,R.bin("+",v269,R.num("1")))
end
R.call(P["push_back"],v262,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v259,v263,R.bin("-",v269,R.num("1"))))
v263 = R.assign(v263,v269)
elseif R.bin("==",v265,R.num("35")) then
local v270 = v263
while (R.bin("<=",v270,v264) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,v270),R.num("10"))) do
v270 = R.assign(v270,R.bin("+",v270,R.num("1")))
end
R.call(P["push_back"],v262,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v259,v263,R.bin("-",v270,R.num("1"))))
v263 = R.assign(v263,v270)
elseif ((R.bin("==",v265,R.num("47")) and R.bin("<",v263,v264)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v263,R.num("1"))),R.num("42"))) then
local v271 = R.bin("+",v263,R.num("2"))
while (R.bin("<=",R.bin("+",v271,R.num("1")),v264) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,v271),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v271,R.num("1"))),R.num("47"))))) do
v271 = R.assign(v271,R.bin("+",v271,R.num("1")))
end
R.call(P["push_back"],v262,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v259,v263,R.bin("+",v271,R.num("1"))))
v263 = R.assign(v263,R.bin("+",v271,R.num("2")))
elseif (((R.bin("==",v265,R.num("40")) and R.bin("<=",R.bin("+",v263,R.num("2")),v264)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v263,R.num("1"))),R.num("42"))) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v263,R.num("2"))),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v263,R.num("2"))),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v263,R.num("2"))),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v263,R.num("2"))),R.num("13")))) then
local v272 = R.bin("+",v263,R.num("2"))
while (R.bin("<=",R.bin("+",v272,R.num("1")),v264) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,v272),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("+",v272,R.num("1"))),R.num("41"))))) do
v272 = R.assign(v272,R.bin("+",v272,R.num("1")))
end
R.call(P["push_back"],v262,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v259,v263,R.bin("+",v272,R.num("1"))))
v263 = R.assign(v263,R.bin("+",v272,R.num("2")))
elseif R.call(v32,v265) then
local v273 = v263
local v274 = R.call(v34,v259,v263)
v263 = R.assign(v263,R.bin("+",v263,R.call(P["len"],v274)))
local v275 = R.call(v36,v260,v274)
local v276 = (R.bin(">",v273,R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,R.bin("-",v273,R.num("1"))),R.num("46")))
if (R.bin(">",R.call(P["len"],v275),R.num("0")) and (not v276)) then
local v277 = v263
while (R.bin("<=",v277,v264) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,v277),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,v277),R.num("9")))) do
v277 = R.assign(v277,R.bin("+",v277,R.num("1")))
end
if (R.bin("<=",v277,v264) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v259,v277),R.num("40"))) then
local v278 = R.call(v53,v259,v277)
local v279 = R.get(v278,R.num("0"))
local v280 = R.get(v278,R.num("1"))
local v281 = R.call(v56,R.call(v55,v275,v279),v260,R.bin("+",v261,R.num("1")))
local v282 = R.call(v54,v259,v273)
if R.bin("!=",v282,"") then
v281 = R.assign(v281,R.call(v57,v281,v282))
end
R.call(P["push_back"],v262,v281)
v263 = R.assign(v263,v280)
else
R.call(P["push_back"],v262,v274)
end
else
R.call(P["push_back"],v262,v274)
end
else
R.call(P["push_back"],v262,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v259,v263,v263))
v263 = R.assign(v263,R.bin("+",v263,R.num("1")))
end
end
do return R.call(P["join"],v262,"") end

end
return R.None
end end
error("no matching clause for m_expand_calls") end)
v23["m_expand_calls"] = v56
v57 = R.fn("m_replace_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"text","indent"},false,false) then
local v283 = R.patternArg(A,K,0,"text")
local v284 = R.patternArg(A,K,1,"indent")

do
local v285 = R.list()
local v286 = R.num("1")
local v287 = R.call(P["len"],v283)
while R.bin("<=",v286,v287) do
local v288 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v283,v286)
if R.bin("==",v288,R.num("10")) then
R.call(P["push_back"],v285,R.bin("+","\n",v284))
else
R.call(P["push_back"],v285,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v283,v286,v286))
end
v286 = R.assign(v286,R.bin("+",v286,R.num("1")))
end
do return R.call(P["join"],v285,"") end

end
return R.None
end end
error("no matching clause for m_replace_newline") end)
v23["m_replace_newline"] = v57
v58 = R.fn("expand_macros",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v289 = R.patternArg(A,K,0,"src")

do
local v290 = R.call(v37,v289)
local v291 = R.get(v290,R.num("0"))
if R.bin("==",R.call(P["len"],v291),R.num("0")) then
do return v289 end
end
local v292 = R.get(v290,R.num("1"))
if R.call(v26,v289,"\n") then
v292 = R.assign(v292,R.bin("+",v292,"\n"))
end
do return R.call(v56,v292,v291,R.num("0")) end

end
return R.None
end end
error("no matching clause for expand_macros") end)
v23["expand_macros"] = v58
end
local v293 = {__module=true}
do
local v294
local v295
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
local v353 = R.list("","",R.num("1"),R.num("1"))
local v354 = ""
local v355 = R.list()
local v356 = false
v294 = R.fn("set_source_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v357 = R.patternArg(A,K,0,"name")

do
v354 = R.assign(v354,v357)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_source_file") end)
v293["set_source_file"] = v294
v295 = R.fn("parser_clear",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
v353 = R.assign(v353,R.list("","",R.num("1"),R.num("1")))
v354 = R.assign(v354,"")
v355 = R.assign(v355,R.list())
v356 = R.assign(v356,false)
do return R["None"] end

end
return R.None
end end
error("no matching clause for parser_clear") end)
v293["parser_clear"] = v295
v296 = R.fn("add_diagnostic",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"file","line","col","msg"},false,false) then
local v358 = R.patternArg(A,K,0,"file")
local v359 = R.patternArg(A,K,1,"line")
local v360 = R.patternArg(A,K,2,"col")
local v361 = R.patternArg(A,K,3,"msg")

do
local v362 = R.list(v358,v359,v360,v361)
if R.bin(">",R.call(P["len"],v355),R.num("0")) then
local v363 = R.get(v355,R.bin("-",R.call(P["len"],v355),R.num("1")))
if (((R.bin("==",R.get(v363,R.num("0")),v358) and R.bin("==",R.get(v363,R.num("1")),v359)) and R.bin("==",R.get(v363,R.num("2")),v360)) and R.bin("==",R.get(v363,R.num("3")),v361)) then
do return R["None"] end
end
end
R.call(P["push_back"],v355,v362)
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_diagnostic") end)
v293["add_diagnostic"] = v296
v297 = R.fn("parser_error_count",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.call(P["len"],v355) end

end
return R.None
end end
error("no matching clause for parser_error_count") end)
v293["parser_error_count"] = v297
v298 = R.fn("parser_errors",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return v355 end

end
return R.None
end end
error("no matching clause for parser_errors") end)
v293["parser_errors"] = v298
v299 = R.fn("print_parser_diagnostics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
for v364 in R.iter(v355) do
if true then
local v365 = v364

if R.bin("!=",R.get(v365,R.num("0")),"") then
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",R.get(v365,R.num("0"))),":"),R.call(R["str"],R.get(v365,R.num("1")))),":"),R.call(R["str"],R.get(v365,R.num("2")))),": "),R.get(v365,R.num("3"))))
else
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",R.call(R["str"],R.get(v365,R.num("1")))),":"),R.call(R["str"],R.get(v365,R.num("2")))),": "),R.get(v365,R.num("3"))))
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for print_parser_diagnostics") end)
v293["print_parser_diagnostics"] = v299
v300 = R.fn("pfail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v366 = R.patternArg(A,K,0,"msg")

do
local v367 = v353
local v368 = R.num("1")
local v369 = R.num("1")
if (R.bin(">",R.call(P["len"],v367),R.num("3")) and R.bin(">",R.get(v367,R.num("2")),R.num("0"))) then
v368 = R.assign(v368,R.get(v367,R.num("2")))
v369 = R.assign(v369,R.get(v367,R.num("3")))
end
R.call(v296,v354,v368,v369,v366)
v356 = R.assign(v356,true)
do return R["None"] end

end
return R.None
end end
error("no matching clause for pfail") end)
v293["pfail"] = v300
v301 = R.fn("fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v370 = R.patternArg(A,K,0,"msg")

do
R.call(v300,v370)
R.call(v299)
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for fail") end)
v293["fail"] = v301
v302 = R.fn("tk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v371 = R.patternArg(A,K,0,"ps")

do
if v356 then
do return R.list("eof","",R.num("0"),R.num("0")) end
end
local v372 = R.get(v371,R.num("0"))
local v373 = R.get(v371,R.num("1"))
if R.bin("<",v373,R.call(P["len"],v372)) then
local v374 = R.get(v372,v373)
v353 = R.assign(v353,v374)
do return v374 end
end
v353 = R.assign(v353,R.list("eof","",R.num("0"),R.num("0")))
do return R.list("eof","",R.num("0"),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk") end)
v293["tk"] = v302
v303 = R.fn("tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v375 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v302,v375),R.num("1")) end

end
return R.None
end end
error("no matching clause for tt") end)
v293["tt"] = v303
v304 = R.fn("tk_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v376 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v302,v376),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk_kind") end)
v293["tk_kind"] = v304
v305 = R.fn("next_tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v377 = R.patternArg(A,K,0,"ps")

do
local v378 = R.get(v377,R.num("0"))
local v379 = R.bin("+",R.get(v377,R.num("1")),R.num("1"))
if R.bin("<",v379,R.call(P["len"],v378)) then
do return R.get(R.get(v378,v379),R.num("1")) end
end
do return "" end

end
return R.None
end end
error("no matching clause for next_tt") end)
v293["next_tt"] = v305
v306 = R.fn("tok_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","offset"},false,false) then
local v380 = R.patternArg(A,K,0,"ps")
local v381 = R.patternArg(A,K,1,"offset")

do
local v382 = R.get(v380,R.num("0"))
local v383 = R.bin("+",R.get(v380,R.num("1")),v381)
if R.bin("<",v383,R.call(P["len"],v382)) then
do return R.get(v382,v383) end
end
do return R.list("eof","",R.num("0"),R.num("0")) end

end
return R.None
end end
error("no matching clause for tok_at") end)
v293["tok_at"] = v306
v307 = R.fn("adv",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v384 = R.patternArg(A,K,0,"ps")

do
if (not v356) then
R.set(v384,R.num("1"),R.bin("+",R.get(v384,R.num("1")),R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for adv") end)
v293["adv"] = v307
v308 = R.fn("eat",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v385 = R.patternArg(A,K,0,"ps")
local v386 = R.patternArg(A,K,1,"text")

do
if v356 then
do return false end
end
if R.bin("==",R.call(v303,v385),v386) then
R.call(v307,v385)
do return true end
end
do return false end

end
return R.None
end end
error("no matching clause for eat") end)
v293["eat"] = v308
v309 = R.fn("token_label",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v387 = R.patternArg(A,K,0,"ps")

do
local v388 = R.call(v302,v387)
if R.bin("==",R.get(v388,R.num("0")),"nl") then
do return "newline" end
end
if R.bin("==",R.get(v388,R.num("0")),"eof") then
do return "end of file" end
end
if R.bin("==",R.get(v388,R.num("1")),"") then
do return R.get(v388,R.num("0")) end
end
do return R.get(v388,R.num("1")) end

end
return R.None
end end
error("no matching clause for token_label") end)
v293["token_label"] = v309
v310 = R.fn("need",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v389 = R.patternArg(A,K,0,"ps")
local v390 = R.patternArg(A,K,1,"text")

do
if v356 then
do return R["None"] end
end
if (not R.call(v308,v389,v390)) then
R.call(v300,R.bin("+",R.bin("+",R.bin("+","expected ",v390)," got "),R.call(v309,v389)))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for need") end)
v293["need"] = v310
v311 = R.fn("need_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v391 = R.patternArg(A,K,0,"ps")
local v392 = R.patternArg(A,K,1,"kind")

do
if v356 then
do return R["None"] end
end
if R.bin("!=",R.call(v304,v391),v392) then
R.call(v300,R.bin("+",R.bin("+",R.bin("+","expected ",v392)," token got "),R.call(v309,v391)))
end
R.call(v307,v391)
do return R["None"] end

end
return R.None
end end
error("no matching clause for need_kind") end)
v293["need_kind"] = v311
v312 = R.fn("end_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v393 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v304,v393),"nl") then
R.call(v307,v393)
elseif (R.bin(">",R.call(P["len"],v393),R.num("2")) and R.get(v393,R.num("2"))) then
R.set(v393,R.num("2"),false)
else
R.call(v311,v393,"nl")
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for end_statement") end)
v293["end_statement"] = v312
v313 = R.fn("trim_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v394 = R.patternArg(A,K,0,"s")

do
local v395 = R.num("1")
local v396 = R.call(P["len"],v394)
while (R.bin("<=",v395,v396) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v394,v395),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v394,v395),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v394,v395),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v394,v395),R.num("13")))) do
v395 = R.assign(v395,R.bin("+",v395,R.num("1")))
end
while (R.bin(">=",v396,v395) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v394,v396),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v394,v396),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v394,v396),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v394,v396),R.num("13")))) do
v396 = R.assign(v396,R.bin("-",v396,R.num("1")))
end
if R.bin("<",v396,v395) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v394,v395,v396) end

end
return R.None
end end
error("no matching clause for trim_doc") end)
v293["trim_doc"] = v313
v314 = R.fn("pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v397 = R.patternArg(A,K,0,"ps")

do
if R.bin(">",R.call(P["len"],v397),R.num("4")) then
do return R.get(v397,R.num("4")) end
end
do return "" end

end
return R.None
end end
error("no matching clause for pending_doc") end)
v293["pending_doc"] = v314
v315 = R.fn("set_pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v398 = R.patternArg(A,K,0,"ps")
local v399 = R.patternArg(A,K,1,"text")

do
while R.bin("<=",R.call(P["len"],v398),R.num("4")) do
R.call(P["push_back"],v398,"")
end
R.set(v398,R.num("4"),v399)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_pending_doc") end)
v293["set_pending_doc"] = v315
v316 = R.fn("clear_pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v400 = R.patternArg(A,K,0,"ps")

do
while R.bin("<=",R.call(P["len"],v400),R.num("4")) do
R.call(P["push_back"],v400,"")
end
R.set(v400,R.num("4"),"")
do return R["None"] end

end
return R.None
end end
error("no matching clause for clear_pending_doc") end)
v293["clear_pending_doc"] = v316
v317 = R.fn("prec",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"oper"},false,false) then
local v401 = R.patternArg(A,K,0,"oper")

do
if (R.bin("==",v401,"or") or R.bin("==",v401,"||")) then
do return R.num("1") end
end
if (R.bin("==",v401,"and") or R.bin("==",v401,"&&")) then
do return R.num("2") end
end
if (((((R.bin("==",v401,"==") or R.bin("==",v401,"!=")) or R.bin("==",v401,"<")) or R.bin("==",v401,"<=")) or R.bin("==",v401,">")) or R.bin("==",v401,">=")) then
do return R.num("3") end
end
if (R.bin("==",v401,"+") or R.bin("==",v401,"-")) then
do return R.num("4") end
end
if ((R.bin("==",v401,"*") or R.bin("==",v401,"/")) or R.bin("==",v401,"%")) then
do return R.num("5") end
end
do return R.num("0") end

end
return R.None
end end
error("no matching clause for prec") end)
v293["prec"] = v317
v318 = R.fn("recover_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","start_pos"},false,false) then
local v402 = R.patternArg(A,K,0,"ps")
local v403 = R.patternArg(A,K,1,"start_pos")

do
local v404 = R.get(v402,R.num("0"))
local v405 = v403
local v406 = R.num("0")
local v407 = R.call(P["len"],v404)
while R.bin("<",v405,v407) do
local v408 = R.get(R.get(v404,v405),R.num("0"))
if R.bin("==",v408,"eof") then
break
end
if R.bin("==",v408,"nl") then
if R.bin("==",v406,R.num("0")) then
v405 = R.assign(v405,R.bin("+",v405,R.num("1")))
if (R.bin("<",v405,v407) and R.bin("==",R.get(R.get(v404,v405),R.num("0")),"indent")) then
v406 = R.assign(v406,R.num("1"))
v405 = R.assign(v405,R.bin("+",v405,R.num("1")))
else
break
end
else
v405 = R.assign(v405,R.bin("+",v405,R.num("1")))
end
elseif R.bin("==",v408,"indent") then
v406 = R.assign(v406,R.bin("+",v406,R.num("1")))
v405 = R.assign(v405,R.bin("+",v405,R.num("1")))
elseif R.bin("==",v408,"dedent") then
if R.bin("==",v406,R.num("0")) then
break
end
v406 = R.assign(v406,R.bin("-",v406,R.num("1")))
v405 = R.assign(v405,R.bin("+",v405,R.num("1")))
if R.bin("==",v406,R.num("0")) then
break
end
else
v405 = R.assign(v405,R.bin("+",v405,R.num("1")))
end
end
R.set(v402,R.num("1"),v405)
v356 = R.assign(v356,false)
do return R["None"] end

end
return R.None
end end
error("no matching clause for recover_statement") end)
v293["recover_statement"] = v318
v319 = R.fn("parse_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v409 = R.patternArg(A,K,0,"ps")

do
local v410 = R.list()
while R.bin("!=",R.call(v304,v409),"eof") do
if R.bin("==",R.call(v304,v409),"nl") then
R.call(v307,v409)
elseif R.bin("==",R.call(v304,v409),"doc") then
R.call(v315,v409,R.call(v313,R.get(R.call(v302,v409),R.num("1"))))
R.call(v307,v409)
else
local v411 = R.get(v409,R.num("1"))
local v412 = R.call(v341,v409)
if v356 then
R.call(v316,v409)
R.call(v318,v409,v411)
else
R.call(P["push_back"],v410,v412)
R.call(v316,v409)
end
end
end
do return v410 end

end
return R.None
end end
error("no matching clause for parse_program") end)
v293["parse_program"] = v319
v320 = R.fn("parse_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v413 = R.patternArg(A,K,0,"ps")

do
R.call(v311,v413,"nl")
R.call(v311,v413,"indent")
local v414 = R.list()
while (R.bin("!=",R.call(v304,v413),"dedent") and R.bin("!=",R.call(v304,v413),"eof")) do
if R.bin("==",R.call(v304,v413),"nl") then
R.call(v307,v413)
elseif R.bin("==",R.call(v304,v413),"doc") then
R.call(v315,v413,R.call(v313,R.get(R.call(v302,v413),R.num("1"))))
R.call(v307,v413)
else
local v415 = R.get(v413,R.num("1"))
local v416 = R.call(v341,v413)
if v356 then
R.call(v316,v413)
R.call(v318,v413,v415)
else
R.call(P["push_back"],v414,v416)
R.call(v316,v413)
end
end
end
R.call(v311,v413,"dedent")
do return v414 end

end
return R.None
end end
error("no matching clause for parse_block") end)
v293["parse_block"] = v320
v321 = R.fn("parse_if",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v417 = R.patternArg(A,K,0,"ps")

do
if v356 then
do return R.list("error") end
end
R.call(v307,v417)
local v418 = R.list()
local v419 = R.call(v342,v417)
R.call(v310,v417,":")
local v420 = R.call(v320,v417)
R.call(P["push_back"],v418,R.list(v419,v420))
while R.bin("==",R.call(v303,v417),"elif") do
R.call(v307,v417)
local v421 = R.call(v342,v417)
R.call(v310,v417,":")
local v422 = R.call(v320,v417)
R.call(P["push_back"],v418,R.list(v421,v422))
end
local v423 = R.list()
if R.bin("==",R.call(v303,v417),"else") then
R.call(v307,v417)
R.call(v310,v417,":")
v423 = R.assign(v423,R.call(v320,v417))
end
do return R.list("if",v418,v423) end

end
return R.None
end end
error("no matching clause for parse_if") end)
v293["parse_if"] = v321
v322 = R.fn("parse_while",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v424 = R.patternArg(A,K,0,"ps")

do
if v356 then
do return R.list("error") end
end
R.call(v307,v424)
local v425 = R.call(v342,v424)
R.call(v310,v424,":")
local v426 = R.call(v320,v424)
do return R.list("while",v425,v426) end

end
return R.None
end end
error("no matching clause for parse_while") end)
v293["parse_while"] = v322
v323 = R.fn("parse_pattern_multi",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v427 = R.patternArg(A,K,0,"ps")

do
if v356 then
do return R.list("pwild") end
end
local v428 = R.call(v326,v427)
if (not R.call(v308,v427,",")) then
do return v428 end
end
local v429 = R.list(v428)
while true do
if v356 then
break
end
R.call(P["push_back"],v429,R.call(v326,v427))
if (not R.call(v308,v427,",")) then
break
end
end
do return R.list("ptuple",v429) end

end
return R.None
end end
error("no matching clause for parse_pattern_multi") end)
v293["parse_pattern_multi"] = v323
v324 = R.fn("parse_for",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v430 = R.patternArg(A,K,0,"ps")
local v431 = R.patternArg(A,K,1,"kind")

do
if v356 then
do return R.list("error") end
end
R.call(v307,v430)
local v432 = R.call(v323,v430)
R.call(v310,v430,"in")
local v433 = R.call(v342,v430)
R.call(v310,v430,":")
local v434 = R.call(v320,v430)
if R.bin("==",v431,"efor") then
do return R.list("for",v432,v433,v434,true) end
end
do return R.list("for",v432,v433,v434,false) end

end
return R.None
end end
error("no matching clause for parse_for") end)
v293["parse_for"] = v324
v325 = R.fn("parse_map_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","typ"},false,false) then
local v435 = R.patternArg(A,K,0,"ps")
local v436 = R.patternArg(A,K,1,"typ")

do
local v437 = R.list()
local v438 = R.list()
if (not R.call(v308,v435,"}")) then
while true do
if v356 then
break
end
local v439 = R.call(v302,v435)
local v440 = R.get(v439,R.num("0"))
local v441 = R.get(v439,R.num("1"))
if R.bin("==",v440,"atom") then
R.call(v307,v435)
local v442 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v441,R.num("2"),R.call(P["len"],v441))
R.call(P["push_back"],v437,R.list("atom",v442))
if R.call(v308,v435,":") then
R.call(P["push_back"],v438,R.call(v326,v435))
else
R.call(P["push_back"],v438,R.list("pvar",v442))
end
elseif R.bin("==",v440,"str") then
R.call(v307,v435)
R.call(P["push_back"],v437,R.list("str",v441))
R.call(v310,v435,":")
R.call(P["push_back"],v438,R.call(v326,v435))
elseif R.bin("==",v441,"[") then
R.call(v307,v435)
local v443 = R.call(v342,v435)
R.call(v310,v435,"]")
R.call(v310,v435,":")
R.call(P["push_back"],v437,v443)
R.call(P["push_back"],v438,R.call(v326,v435))
elseif R.bin("==",v440,"name") then
R.call(v307,v435)
R.call(P["push_back"],v437,R.list("atom",v441))
if R.call(v308,v435,":") then
R.call(P["push_back"],v438,R.call(v326,v435))
else
R.call(P["push_back"],v438,R.list("pvar",v441))
end
else
R.call(v300,R.bin("+","bad map pattern key ",v441))
break
end
if (not R.call(v308,v435,",")) then
R.call(v310,v435,"}")
break
end
end
end
do return R.list("pmap",v436,v437,v438) end

end
return R.None
end end
error("no matching clause for parse_map_pattern") end)
v293["parse_map_pattern"] = v325
v326 = R.fn("parse_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v444 = R.patternArg(A,K,0,"ps")

do
if v356 then
do return R.list("pwild") end
end
local v445 = R.call(v302,v444)
local v446 = R.get(v445,R.num("0"))
local v447 = R.get(v445,R.num("1"))
if R.bin("==",v447,"{") then
R.call(v307,v444)
do return R.call(v325,v444,"") end
end
if ((R.bin("==",v446,"name") and R.bin("==",R.call(v305,v444),"%")) and R.bin("==",R.get(R.call(v306,v444,R.num("2")),R.num("1")),"{")) then
R.call(v307,v444)
R.call(v307,v444)
R.call(v307,v444)
do return R.call(v325,v444,v447) end
end
if R.bin("==",v447,"_") then
R.call(v307,v444)
do return R.list("pwild") end
end
if R.bin("==",v446,"num") then
R.call(v307,v444)
do return R.list("plit",R.list("num",v447)) end
end
if R.bin("==",v447,"^") then
R.call(v307,v444)
local v448 = R.call(v303,v444)
R.call(v307,v444)
do return R.list("plit",R.list("var",v448)) end
end
if R.bin("==",v447,"$") then
R.call(v307,v444)
local v449 = R.call(v303,v444)
R.call(v307,v444)
do return R.list("plit",R.list("var",v449)) end
end
if ((R.bin("==",v446,"name") and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v447,R.num("1"),R.num("1")),"$")) and R.bin(">",R.call(P["len"],v447),R.num("1"))) then
R.call(v307,v444)
do return R.list("plit",R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v447,R.num("2"),R.call(P["len"],v447)))) end
end
if R.bin("==",v446,"str") then
R.call(v307,v444)
if ((R.bin("==",R.call(v303,v444),"<>") or R.bin("==",R.call(v303,v444),"+")) or R.bin("==",R.call(v303,v444),"..")) then
R.call(v307,v444)
do return R.list("pprefix",R.list("str",v447),R.call(v326,v444)) end
end
do return R.list("plit",R.list("str",v447)) end
end
if R.bin("==",v446,"atom") then
R.call(v307,v444)
local v450 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v447,R.num("2"),R.call(P["len"],v447))
do return R.list("plit",R.list("atom",v450)) end
end
if (R.bin("==",v447,"true") or R.bin("==",v447,"false")) then
R.call(v307,v444)
do return R.list("plit",R.list("bool",v447)) end
end
if R.bin("==",v447,"None") then
R.call(v307,v444)
do return R.list("plit",R.list("none")) end
end
if R.bin("==",v447,"[") then
R.call(v307,v444)
local v451 = R.list()
local v452 = R.list()
if (not R.call(v308,v444,"]")) then
while true do
if v356 then
break
end
R.call(P["push_back"],v451,R.call(v326,v444))
if R.call(v308,v444,"|") then
v452 = R.assign(v452,R.list(R.call(v326,v444)))
R.call(v310,v444,"]")
break
end
if (not R.call(v308,v444,",")) then
R.call(v310,v444,"]")
break
end
end
end
do return R.list("plist",v451,v452) end
end
if R.bin("==",v447,"(") then
R.call(v307,v444)
local v453 = R.list()
if (not R.call(v308,v444,")")) then
while true do
if v356 then
break
end
R.call(P["push_back"],v453,R.call(v326,v444))
if (not R.call(v308,v444,",")) then
R.call(v310,v444,")")
break
end
end
end
do return R.list("ptuple",v453) end
end
if R.bin("==",v446,"name") then
R.call(v307,v444)
if R.bin("==",R.call(v303,v444),"(") then
R.call(v307,v444)
local v454 = R.list()
if (not R.call(v308,v444,")")) then
while true do
if v356 then
break
end
R.call(P["push_back"],v454,R.call(v326,v444))
if (not R.call(v308,v444,",")) then
R.call(v310,v444,")")
break
end
end
end
do return R.list("ptag",v447,v454) end
end
do return R.list("pvar",v447) end
end
R.call(v300,R.bin("+","bad pattern token ",v447))
do return R.list("pwild") end

end
return R.None
end end
error("no matching clause for parse_pattern") end)
v293["parse_pattern"] = v326
v327 = R.fn("read_annotation",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","mode"},false,false) then
local v455 = R.patternArg(A,K,0,"ps")
local v456 = R.patternArg(A,K,1,"mode")

do
if v356 then
do return R.list() end
end
local v457 = R.list()
local v458 = R.num("0")
while true do
if v356 then
break
end
local v459 = R.call(v302,v455)
local v460 = R.get(v459,R.num("0"))
local v461 = R.get(v459,R.num("1"))
if (((R.bin("==",v460,"eof") or R.bin("==",v460,"nl")) or R.bin("==",v460,"indent")) or R.bin("==",v460,"dedent")) then
break
end
if R.bin("==",v458,R.num("0")) then
if (R.bin("==",v456,"param") and ((R.bin("==",v461,",") or R.bin("==",v461,")")) or R.bin("==",v461,"\\\\"))) then
break
end
if (R.bin("==",v456,"closure_param") and ((R.bin("==",v461,",") or R.bin("==",v461,"|")) or R.bin("==",v461,")"))) then
break
end
if (R.bin("==",v456,"return") and (R.bin("==",v461,"=") or R.bin("==",v461,"when"))) then
break
end
if (R.bin("==",v456,"decl") and (R.bin("==",v461,"=") or R.bin("==",v461,":="))) then
break
end
end
if ((R.bin("==",v461,"(") or R.bin("==",v461,"[")) or R.bin("==",v461,"{")) then
v458 = R.assign(v458,R.bin("+",v458,R.num("1")))
elseif ((R.bin("==",v461,")") or R.bin("==",v461,"]")) or R.bin("==",v461,"}")) then
v458 = R.assign(v458,R.bin("-",v458,R.num("1")))
end
R.call(P["push_back"],v457,v461)
R.call(v307,v455)
end
do return v457 end

end
return R.None
end end
error("no matching clause for read_annotation") end)
v293["read_annotation"] = v327
v328 = R.fn("parse_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","closing"},false,false) then
local v462 = R.patternArg(A,K,0,"ps")
local v463 = R.patternArg(A,K,1,"closing")

do
R.call(v310,v462,"(")
local v464 = R.list()
local v465 = R.list()
local v466 = R.list()
local v467 = R.list()
local v468 = R.num("0")
if (not R.call(v308,v462,")")) then
while true do
if v356 then
break
end
if (R.bin("==",R.call(v303,v462),"*") or R.bin("==",R.call(v303,v462),"**")) then
local v469 = R.call(v303,v462)
R.call(v307,v462)
local v470 = R.call(v326,v462)
if R.call(v308,v462,":") then
v470 = R.assign(v470,R.list("pann",v470,R.call(v327,v462,"param")))
end
if R.bin("==",v469,"**") then
v467 = R.assign(v467,v470)
else
v466 = R.assign(v466,v470)
end
else
R.call(P["push_back"],v464,R.call(v326,v462))
R.call(P["push_back"],v465,R.list())
if R.call(v308,v462,":") then
local v471 = R.call(v327,v462,"param")
local v472 = v468
while R.bin("<",v472,R.call(P["len"],v464)) do
R.set(v464,v472,R.list("pann",R.get(v464,v472),v471))
v472 = R.assign(v472,R.bin("+",v472,R.num("1")))
end
v468 = R.assign(v468,R.call(P["len"],v464))
end
if R.call(v308,v462,"\\\\") then
R.set(v465,R.bin("-",R.call(P["len"],v465),R.num("1")),R.list(R.call(v342,v462)))
end
end
if (not R.call(v308,v462,",")) then
R.call(v310,v462,v463)
break
end
end
end
do return R.list(v464,v465,v466,v467) end

end
return R.None
end end
error("no matching clause for parse_params") end)
v293["parse_params"] = v328
v329 = R.fn("parse_closure_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v473 = R.patternArg(A,K,0,"ps")

do
local v474 = R.list()
local v475 = R.list()
local v476 = R.list()
if R.bin("==",R.call(v303,v473),"|") then
R.call(v307,v473)
do return R.list(v474,v475,v476) end
end
while true do
if v356 then
break
end
if (R.bin("==",R.call(v303,v473),"*") or R.bin("==",R.call(v303,v473),"**")) then
local v477 = R.call(v303,v473)
R.call(v307,v473)
local v478 = R.call(v326,v473)
if R.bin("==",v477,"**") then
v476 = R.assign(v476,v478)
else
v475 = R.assign(v475,v478)
end
else
local v479 = R.call(v326,v473)
if R.call(v308,v473,":") then
v479 = R.assign(v479,R.list("pann",v479,R.call(v327,v473,"closure_param")))
end
R.call(P["push_back"],v474,v479)
end
if (not R.call(v308,v473,",")) then
R.call(v310,v473,"|")
break
end
end
do return R.list(v474,v475,v476) end

end
return R.None
end end
error("no matching clause for parse_closure_params") end)
v293["parse_closure_params"] = v329
v330 = R.fn("parse_clause_generics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v480 = R.patternArg(A,K,0,"ps")

do
local v481 = R.list()
while R.bin("==",R.call(v303,v480),"'") do
R.call(v307,v480)
local v482 = R.call(v303,v480)
R.call(v307,v480)
R.call(P["push_back"],v481,R.bin("+","'",v482))
end
do return v481 end

end
return R.None
end end
error("no matching clause for parse_clause_generics") end)
v293["parse_clause_generics"] = v330
v331 = R.fn("parse_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","decorators","doc"},false,false) then
local v483 = R.patternArg(A,K,0,"ps")
local v484 = R.patternArg(A,K,1,"decorators")
local v485 = R.patternArg(A,K,2,"doc")

do
local v486 = R.call(v303,v483)
R.call(v307,v483)
local v487 = R.call(v303,v483)
R.call(v307,v483)
local v488 = R.list()
while true do
if v356 then
break
end
local v489 = R.call(v330,v483)
if R.bin("!=",R.call(v303,v483),"(") then
R.call(v300,"expected function parameters")
break
end
local v490 = R.call(v328,v483,")")
local v491 = R.get(v490,R.num("0"))
local v492 = R.get(v490,R.num("1"))
local v493 = R.get(v490,R.num("2"))
local v494 = R.get(v490,R.num("3"))
local v495 = R.list()
if R.call(v308,v483,":") then
v495 = R.assign(v495,R.call(v327,v483,"return"))
end
local v496 = R.list()
if R.call(v308,v483,"when") then
v496 = R.assign(v496,R.list(R.call(v342,v483)))
end
R.call(v310,v483,"=")
local v497 = R.call(v320,v483)
R.call(P["push_back"],v488,R.list(v491,v492,v496,v497,v495,v489,v493,v494))
if (((R.bin("==",R.call(v303,v483),"fun") or R.bin("==",R.call(v303,v483),"op")) and R.bin("==",R.call(v303,v483),v486)) and R.bin("==",R.call(v305,v483),v487)) then
R.call(v307,v483)
R.call(v307,v483)
else
break
end
end
do return R.list(v486,v487,v488,v484,v485) end

end
return R.None
end end
error("no matching clause for parse_function") end)
v293["parse_function"] = v331
v332 = R.fn("parse_typedef",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v498 = R.patternArg(A,K,0,"ps")

do
if v356 then
do return R.list("error") end
end
R.call(v307,v498)
local v499 = R.call(v303,v498)
R.call(v307,v498)
local v500 = R.list()
while R.bin("==",R.call(v303,v498),"'") do
R.call(v307,v498)
R.call(P["push_back"],v500,R.bin("+","'",R.call(v303,v498)))
R.call(v307,v498)
end
R.call(v310,v498,"=")
local v501 = R.call(v327,v498,"typedef")
R.call(v312,v498)
do return R.list("typedef",v499,v500,v501) end

end
return R.None
end end
error("no matching clause for parse_typedef") end)
v293["parse_typedef"] = v332
v333 = R.fn("parse_use",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v502 = R.patternArg(A,K,0,"ps")

do
if v356 then
do return R.list("error") end
end
R.call(v307,v502)
local v503 = R.list(R.list("name",R.call(v303,v502)))
R.call(v307,v502)
while true do
if v356 then
break
end
if R.bin("==",R.call(v303,v502),"...") then
R.call(v307,v502)
R.call(P["push_back"],v503,R.list("all"))
break
end
if (not R.call(v308,v502,".")) then
break
end
if R.bin("==",R.call(v303,v502),"...") then
R.call(v307,v502)
R.call(P["push_back"],v503,R.list("all"))
break
end
if R.call(v308,v502,"{") then
local v504 = R.list()
if (not R.call(v308,v502,"}")) then
while true do
if v356 then
break
end
R.call(P["push_back"],v504,R.call(v303,v502))
R.call(v307,v502)
if (not R.call(v308,v502,",")) then
R.call(v310,v502,"}")
break
end
end
end
R.call(P["push_back"],v503,R.list("group",v504))
break
end
R.call(P["push_back"],v503,R.list("name",R.call(v303,v502)))
R.call(v307,v502)
end
R.call(v312,v502)
do return R.list("use",v503) end

end
return R.None
end end
error("no matching clause for parse_use") end)
v293["parse_use"] = v333
v334 = R.fn("parse_mod",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v505 = R.patternArg(A,K,0,"ps")

do
if v356 then
do return R.list("error") end
end
R.call(v307,v505)
local v506 = R.call(v303,v505)
R.call(v307,v505)
R.call(v310,v505,":")
local v507 = R.call(v320,v505)
do return R.list("mod",v506,v507) end

end
return R.None
end end
error("no matching clause for parse_mod") end)
v293["parse_mod"] = v334
v335 = R.fn("label_active",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","name"},false,false) then
local v508 = R.patternArg(A,K,0,"ps")
local v509 = R.patternArg(A,K,1,"name")

do
if R.bin("<",R.call(P["len"],v508),R.num("4")) then
do return false end
end
for v510 in R.iter(R.get(v508,R.num("3"))) do
if true then
local v511 = v510

if R.bin("==",v511,v509) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_active") end)
v293["label_active"] = v335
v336 = R.fn("scan_top_assign",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","want"},false,false) then
local v512 = R.patternArg(A,K,0,"ps")
local v513 = R.patternArg(A,K,1,"want")

do
local v514 = R.get(v512,R.num("0"))
local v515 = R.get(v512,R.num("1"))
local v516 = R.num("0")
while R.bin("<",v515,R.call(P["len"],v514)) do
local v517 = R.get(v514,v515)
local v518 = R.get(v517,R.num("0"))
local v519 = R.get(v517,R.num("1"))
if (((R.bin("==",v518,"nl") or R.bin("==",v518,"eof")) or R.bin("==",v518,"indent")) or R.bin("==",v518,"dedent")) then
do return false end
end
if (R.bin("==",v516,R.num("0")) and R.bin("==",v519,v513)) then
do return true end
end
if ((R.bin("==",v519,"(") or R.bin("==",v519,"[")) or R.bin("==",v519,"{")) then
v516 = R.assign(v516,R.bin("+",v516,R.num("1")))
elseif ((R.bin("==",v519,")") or R.bin("==",v519,"]")) or R.bin("==",v519,"}")) then
v516 = R.assign(v516,R.bin("-",v516,R.num("1")))
end
v515 = R.assign(v515,R.bin("+",v515,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_top_assign") end)
v293["scan_top_assign"] = v336
v337 = R.fn("parse_arg_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v520 = R.patternArg(A,K,0,"ps")

do
local v521 = R.list()
if v356 then
do return v521 end
end
if R.call(v308,v520,")") then
do return v521 end
end
while true do
if v356 then
break
end
if R.call(v308,v520,"*") then
R.call(P["push_back"],v521,R.list("spread",R.call(v342,v520)))
elseif R.call(v308,v520,"**") then
R.call(P["push_back"],v521,R.list("kwspread",R.call(v342,v520)))
elseif (R.bin("==",R.call(v304,v520),"name") and R.bin("==",R.call(v305,v520),"=")) then
local v522 = R.call(v303,v520)
R.call(v307,v520)
R.call(v307,v520)
R.call(P["push_back"],v521,R.list("named",v522,R.call(v342,v520)))
else
R.call(P["push_back"],v521,R.call(v342,v520))
end
if R.call(v308,v520,",") then
if R.call(v308,v520,")") then
break
end
else
R.call(v310,v520,")")
break
end
end
do return v521 end

end
return R.None
end end
error("no matching clause for parse_arg_list") end)
v293["parse_arg_list"] = v337
v338 = R.fn("parse_decorator_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v523 = R.patternArg(A,K,0,"ps")

do
local v524 = R.call(v302,v523)
R.call(v307,v523)
local v525 = R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.get(v524,R.num("1")),R.num("2"),R.call(P["len"],R.get(v524,R.num("1")))))
if R.bin("==",R.call(v303,v523),"(") then
R.call(v307,v523)
v525 = R.assign(v525,R.list("call",v525,R.call(v337,v523)))
end
do return v525 end

end
return R.None
end end
error("no matching clause for parse_decorator_expr") end)
v293["parse_decorator_expr"] = v338
v339 = R.fn("scan_send",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v526 = R.patternArg(A,K,0,"ps")

do
local v527 = R.get(v526,R.num("0"))
local v528 = R.get(v526,R.num("1"))
local v529 = R.num("0")
local v530 = true
while R.bin("<",v528,R.call(P["len"],v527)) do
local v531 = R.get(v527,v528)
local v532 = R.get(v531,R.num("0"))
local v533 = R.get(v531,R.num("1"))
if (((R.bin("==",v532,"nl") or R.bin("==",v532,"eof")) or R.bin("==",v532,"indent")) or R.bin("==",v532,"dedent")) then
do return false end
end
if R.bin("==",v529,R.num("0")) then
if (R.bin("==",v533,":=") or R.bin("==",v533,"=")) then
do return false end
end
if R.bin("==",v533,"<-") then
if v530 then
do return false end
end
local v534 = R.get(R.get(v527,R.bin("-",v528,R.num("1"))),R.num("1"))
if ((R.bin("!=",R.call(v317,v534),R.num("0")) or R.bin("==",v534,"not")) or R.bin("==",v534,"!")) then
do local unused = R["None"] end
else
do return true end
end
end
end
if ((R.bin("==",v533,"(") or R.bin("==",v533,"[")) or R.bin("==",v533,"{")) then
v529 = R.assign(v529,R.bin("+",v529,R.num("1")))
elseif ((R.bin("==",v533,")") or R.bin("==",v533,"]")) or R.bin("==",v533,"}")) then
v529 = R.assign(v529,R.bin("-",v529,R.num("1")))
end
v530 = R.assign(v530,false)
v528 = R.assign(v528,R.bin("+",v528,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_send") end)
v293["scan_send"] = v339
v340 = R.fn("parse_select",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v535 = R.patternArg(A,K,0,"ps")

do
if v356 then
do return R.list("error") end
end
R.call(v307,v535)
R.call(v310,v535,":")
R.call(v311,v535,"nl")
R.call(v311,v535,"indent")
local v536 = R.list()
while (((not v356) and R.bin("!=",R.call(v304,v535),"dedent")) and R.bin("!=",R.call(v304,v535),"eof")) do
if R.bin("==",R.call(v304,v535),"nl") then
R.call(v307,v535)
elseif R.bin("==",R.call(v303,v535),"default") then
R.call(v307,v535)
R.call(v310,v535,":")
local v537 = R.call(v320,v535)
R.call(P["push_back"],v536,R.list("default",v537))
else
R.call(v310,v535,"case")
if (R.bin("==",R.call(v304,v535),"name") and R.bin("==",R.call(v305,v535),":=")) then
local v538 = R.call(v303,v535)
R.call(v307,v535)
R.call(v307,v535)
local v539 = R.call(v342,v535)
R.call(v310,v535,":")
local v540 = R.call(v320,v535)
R.call(P["push_back"],v536,R.list("recv",v538,R.get(v539,R.num("1")),v540))
else
local v541 = R.call(v342,v535)
if R.bin("==",R.call(v303,v535),"<-") then
R.call(v307,v535)
local v542 = R.call(v342,v535)
R.call(v310,v535,":")
local v543 = R.call(v320,v535)
R.call(P["push_back"],v536,R.list("send",v541,v542,v543))
else
R.call(v310,v535,":")
local v544 = R.call(v320,v535)
if R.bin("==",R.get(v541,R.num("0")),"receive") then
R.call(P["push_back"],v536,R.list("recv","",R.get(v541,R.num("1")),v544))
else
R.call(v300,"invalid select case")
end
end
end
end
end
R.call(v311,v535,"dedent")
do return R.list("select",v536) end

end
return R.None
end end
error("no matching clause for parse_select") end)
v293["parse_select"] = v340
v341 = R.fn("parse_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v545 = R.patternArg(A,K,0,"ps")

do
if v356 then
do return R.list("error") end
end
local v546 = R.call(v302,v545)
local v547 = R.get(v546,R.num("1"))
local v548 = R.call(v314,v545)
local v549 = R.list()
if ((R.bin("==",R.get(v546,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v547),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v547,R.num("1"),R.num("1")),"@")) then
while ((R.bin("==",R.call(v304,v545),"atom") and R.bin(">",R.call(P["len"],R.call(v303,v545)),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.call(v303,v545),R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v549,R.call(v338,v545))
if R.call(v308,v545,";") then
do local unused = R["None"] end
end
while R.bin("==",R.call(v304,v545),"nl") do
R.call(v307,v545)
end
end
if (R.bin("==",R.call(v303,v545),"fun") or R.bin("==",R.call(v303,v545),"op")) then
do return R.call(v331,v545,v549,v548) end
end
if (R.bin("==",R.call(v304,v545),"name") and R.bin("==",R.call(v305,v545),":=")) then
local v550 = R.call(v303,v545)
R.call(v307,v545)
R.call(v307,v545)
local v551 = R.call(v342,v545)
R.call(v312,v545)
do return R.list("decl",v550,R.list("decorate",v549,v551)) end
end
R.call(v300,"expected function or declaration after decorator")
end
if R.bin("==",v547,"use") then
do return R.call(v333,v545) end
end
if R.bin("==",v547,"typedef") then
do return R.call(v332,v545) end
end
if R.bin("==",v547,"select") then
do return R.call(v340,v545) end
end
if R.bin("==",v547,"mod") then
do return R.call(v334,v545) end
end
if (R.bin("==",v547,"fun") or R.bin("==",v547,"op")) then
do return R.call(v331,v545,v549,v548) end
end
if R.bin("==",v547,"yield") then
R.call(v307,v545)
if R.bin("==",R.call(v304,v545),"nl") then
R.call(v311,v545,"nl")
do return R.list("yield",R.list("none")) end
end
local v552 = R.call(v342,v545)
R.call(v312,v545)
do return R.list("yield",v552) end
end
if R.bin("==",v547,"go") then
R.call(v307,v545)
local v553 = R.call(v342,v545)
R.call(v312,v545)
do return R.list("go",v553) end
end
if (((R.bin("==",R.get(v546,R.num("0")),"name") or R.bin("==",v547,"block")) and R.bin("==",R.call(v305,v545),":")) and R.bin("==",R.get(R.call(v306,v545,R.num("2")),R.num("0")),"nl")) then
local v554 = v547
R.call(v307,v545)
R.call(v307,v545)
if R.bin("<",R.call(P["len"],v545),R.num("4")) then
R.call(P["push_back"],v545,R.list())
end
R.call(P["push_back"],R.get(v545,R.num("3")),v554)
local v555 = R.call(v320,v545)
R.call(P["remove"],R.get(v545,R.num("3")),R.bin("-",R.call(P["len"],R.get(v545,R.num("3"))),R.num("1")))
do return R.list("labeled",v554,v555) end
end
if R.bin("==",v547,"if") then
do return R.call(v321,v545) end
end
if R.bin("==",v547,"while") then
do return R.call(v322,v545) end
end
if (R.bin("==",v547,"for") or R.bin("==",v547,"efor")) then
do return R.call(v324,v545,v547) end
end
if R.bin("==",v547,"return") then
R.call(v307,v545)
if R.bin("==",R.call(v304,v545),"nl") then
R.call(v311,v545,"nl")
do return R.list("return",R.list("none")) end
end
local v556 = R.call(v342,v545)
R.call(v312,v545)
do return R.list("return",v556) end
end
if R.bin("==",v547,"break") then
R.call(v307,v545)
if R.bin("==",R.call(v304,v545),"nl") then
R.call(v311,v545,"nl")
do return R.list("break") end
end
local v557 = R.call(v302,v545)
if ((R.bin("==",R.get(v557,R.num("0")),"name") and R.bin("==",R.get(R.call(v306,v545,R.num("1")),R.num("0")),"nl")) and R.call(v335,v545,R.get(v557,R.num("1")))) then
R.call(v307,v545)
R.call(v312,v545)
do return R.list("break_label",R.get(v557,R.num("1"))) end
end
local v558 = R.call(v342,v545)
R.call(v312,v545)
do return R.list("break_value",v558) end
end
if (R.bin("==",R.get(v546,R.num("0")),"name") and R.bin("==",R.call(v305,v545),":=")) then
R.call(v307,v545)
R.call(v307,v545)
local v559 = R.call(v342,v545)
R.call(v312,v545)
do return R.list("decl",v547,v559) end
end
if R.call(v339,v545) then
local v560 = R.call(v342,v545)
R.call(v310,v545,"<-")
local v561 = R.call(v342,v545)
R.call(v312,v545)
do return R.list("send",v560,v561) end
end
if (R.bin("==",R.get(v546,R.num("0")),"name") and R.bin("==",R.call(v305,v545),":")) then
R.call(v307,v545)
R.call(v307,v545)
local v562 = R.call(v327,v545,"decl")
if R.bin("==",R.call(P["len"],v562),R.num("0")) then
R.call(v300,"empty type annotation")
end
if ((not R.call(v308,v545,"=")) and (not R.call(v308,v545,":="))) then
R.call(v300,"expected = after type annotation")
end
local v563 = R.call(v342,v545)
if ((R.bin(">",R.call(P["len"],v562),R.num("0")) and R.bin("==",R.get(v563,R.num("0")),"maplit")) and R.bin("==",R.get(v563,R.num("1")),"")) then
R.set(v563,R.num("1"),R.get(v562,R.num("0")))
end
R.call(v312,v545)
do return R.list("decl_typed",v547,v562,v563) end
end
if R.call(v336,v545,":=") then
local v564 = R.call(v323,v545)
R.call(v310,v545,":=")
local v565 = R.call(v342,v545)
R.call(v312,v545)
do return R.list("destructure",v564,v565) end
end
local v566 = R.call(v342,v545)
if R.bin("==",R.call(v303,v545),"=") then
R.call(v307,v545)
local v567 = R.call(v342,v545)
R.call(v312,v545)
do return R.list("assign",v566,v567) end
end
R.call(v312,v545)
do return R.list("expr",v566) end

end
return R.None
end end
error("no matching clause for parse_statement") end)
v293["parse_statement"] = v341
v342 = R.fn("parse_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v568 = R.patternArg(A,K,0,"ps")

do
if v356 then
do return R.list("none") end
end
do return R.call(v343,v568,R.num("1")) end

end
return R.None
end end
error("no matching clause for parse_expr") end)
v293["parse_expr"] = v342
v343 = R.fn("parse_binary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","minp"},false,false) then
local v569 = R.patternArg(A,K,0,"ps")
local v570 = R.patternArg(A,K,1,"minp")

do
local v571 = R.call(v344,v569)
while true do
if v356 then
break
end
local v572 = R.call(v303,v569)
local v573 = R.call(v317,v572)
if (R.bin("==",v573,R.num("0")) or R.bin("<",v573,v570)) then
break
end
R.call(v307,v569)
local v574 = R.call(v343,v569,R.bin("+",v573,R.num("1")))
v571 = R.assign(v571,R.list("binary",v572,v571,v574))
end
do return v571 end

end
return R.None
end end
error("no matching clause for parse_binary") end)
v293["parse_binary"] = v343
v344 = R.fn("parse_unary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v575 = R.patternArg(A,K,0,"ps")

do
local v576 = R.call(v303,v575)
if ((R.bin("==",v576,"-") or R.bin("==",v576,"not")) or R.bin("==",v576,"!")) then
R.call(v307,v575)
do return R.list("unary",v576,R.call(v344,v575)) end
end
if R.bin("==",v576,"<-") then
R.call(v307,v575)
do return R.list("receive",R.call(v345,v575)) end
end
do return R.call(v345,v575) end

end
return R.None
end end
error("no matching clause for parse_unary") end)
v293["parse_unary"] = v344
v345 = R.fn("parse_postfix",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v577 = R.patternArg(A,K,0,"ps")

do
local v578 = R.call(v352,v577)
while true do
if v356 then
break
end
if R.bin("==",R.call(v303,v577),"(") then
R.call(v307,v577)
local v579 = R.call(v337,v577)
v578 = R.assign(v578,R.list("call",v578,v579))
elseif R.bin("==",R.call(v303,v577),".") then
R.call(v307,v577)
local v580 = R.call(v303,v577)
R.call(v307,v577)
v578 = R.assign(v578,R.list("field",v578,v580))
elseif R.bin("==",R.call(v303,v577),"[") then
R.call(v307,v577)
local v581 = R.call(v342,v577)
R.call(v310,v577,"]")
v578 = R.assign(v578,R.list("index",v578,v581))
elseif R.bin("==",R.call(v303,v577),"?") then
R.call(v307,v577)
v578 = R.assign(v578,R.list("propagate",v578))
else
break
end
end
do return v578 end

end
return R.None
end end
error("no matching clause for parse_postfix") end)
v293["parse_postfix"] = v345
v346 = R.fn("parse_map_entries",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","map_keys","vals"},false,false) then
local v582 = R.patternArg(A,K,0,"ps")
local v583 = R.patternArg(A,K,1,"map_keys")
local v584 = R.patternArg(A,K,2,"vals")

do
while ((not v356) and (not R.call(v308,v582,"}"))) do
local v585 = R.call(v302,v582)
local v586 = R.get(v585,R.num("0"))
local v587 = R.get(v585,R.num("1"))
if R.bin("==",v586,"atom") then
R.call(v307,v582)
local v588 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v587,R.num("2"),R.call(P["len"],v587))
R.call(P["push_back"],v583,R.list("atom",v588))
if R.call(v308,v582,":") then
R.call(P["push_back"],v584,R.call(v342,v582))
else
R.call(P["push_back"],v584,R.list("var",v588))
end
elseif R.bin("==",v586,"str") then
R.call(v307,v582)
R.call(P["push_back"],v583,R.list("str",v587))
R.call(v310,v582,":")
R.call(P["push_back"],v584,R.call(v342,v582))
elseif R.bin("==",v587,"[") then
R.call(v307,v582)
local v589 = R.call(v342,v582)
R.call(v310,v582,"]")
R.call(v310,v582,":")
R.call(P["push_back"],v583,v589)
R.call(P["push_back"],v584,R.call(v342,v582))
elseif R.bin("==",v586,"name") then
R.call(v307,v582)
R.call(P["push_back"],v583,R.list("atom",v587))
R.call(v310,v582,":")
R.call(P["push_back"],v584,R.call(v342,v582))
else
R.call(v300,R.bin("+","bad map key ",v587))
break
end
if (not R.call(v308,v582,",")) then
R.call(v310,v582,"}")
break
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_map_entries") end)
v293["parse_map_entries"] = v346
v347 = R.fn("parse_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v590 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v304,v590),"nl") then
do return R.list(R.call(v320,v590),true) end
end
local v591 = R.call(v342,v590)
do return R.list(R.list(R.list("expr",v591)),false) end

end
return R.None
end end
error("no matching clause for parse_branch_body") end)
v293["parse_branch_body"] = v347
v348 = R.fn("parse_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v592 = R.patternArg(A,K,0,"ps")

do
R.call(v307,v592)
local v593 = R.list()
local v594 = R.call(v342,v592)
R.call(v310,v592,":")
local v595 = R.call(v347,v592)
R.call(P["push_back"],v593,R.list(v594,R.get(v595,R.num("0"))))
local v596 = R.get(v595,R.num("1"))
while R.bin("==",R.call(v303,v592),"elif") do
R.call(v307,v592)
local v597 = R.call(v342,v592)
R.call(v310,v592,":")
local v598 = R.call(v347,v592)
R.call(P["push_back"],v593,R.list(v597,R.get(v598,R.num("0"))))
v596 = R.assign(v596,R.get(v598,R.num("1")))
end
local v599 = R.list()
if R.bin("==",R.call(v303,v592),"else") then
R.call(v307,v592)
R.call(v310,v592,":")
local v600 = R.call(v347,v592)
v599 = R.assign(v599,R.get(v600,R.num("0")))
v596 = R.assign(v596,R.get(v600,R.num("1")))
end
if v596 then
R.set(v592,R.num("2"),true)
end
do return R.list("ifexpr",v593,v599) end

end
return R.None
end end
error("no matching clause for parse_if_expr") end)
v293["parse_if_expr"] = v348
v349 = R.fn("parse_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v601 = R.patternArg(A,K,0,"ps")

do
R.call(v307,v601)
local v602 = R.list(R.call(v342,v601))
while R.call(v308,v601,",") do
R.call(P["push_back"],v602,R.call(v342,v601))
end
R.call(v310,v601,":")
R.call(v311,v601,"nl")
R.call(v311,v601,"indent")
local v603 = R.list()
while (((not v356) and R.bin("!=",R.call(v304,v601),"dedent")) and R.bin("!=",R.call(v304,v601),"eof")) do
if R.bin("==",R.call(v304,v601),"nl") then
R.call(v307,v601)
else
local v604 = R.call(v323,v601)
local v605 = R.list()
if R.call(v308,v601,"when") then
v605 = R.assign(v605,R.list(R.call(v342,v601)))
end
R.call(v310,v601,"=>")
local v606 = R.list()
if R.bin("==",R.call(v304,v601),"nl") then
v606 = R.assign(v606,R.call(v320,v601))
elseif (R.bin("==",R.call(v303,v601),"_") and R.bin("==",R.call(v305,v601),"")) then
R.call(v307,v601)
R.call(v311,v601,"nl")
else
local v607 = R.call(v342,v601)
v606 = R.assign(v606,R.list(R.list("expr",v607)))
R.call(v312,v601)
end
R.call(P["push_back"],v603,R.list(v604,v605,v606))
end
end
R.call(v311,v601,"dedent")
R.set(v601,R.num("2"),true)
do return R.list("matchexpr",v602,v603) end

end
return R.None
end end
error("no matching clause for parse_match_expr") end)
v293["parse_match_expr"] = v349
v350 = R.fn("parse_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v608 = R.patternArg(A,K,0,"ps")
local v609 = R.patternArg(A,K,1,"kind")

do
R.call(v307,v608)
if R.bin("==",v609,"while") then
local v610 = R.call(v342,v608)
R.call(v310,v608,":")
local v611 = R.call(v320,v608)
R.set(v608,R.num("2"),true)
do return R.list("loopexpr","while",v610,R.list(),R.list(),v611) end
end
if (R.bin("==",v609,"for") or R.bin("==",v609,"efor")) then
local v612 = R.call(v323,v608)
R.call(v310,v608,"in")
local v613 = R.call(v342,v608)
R.call(v310,v608,":")
local v614 = R.call(v320,v608)
R.set(v608,R.num("2"),true)
do return R.list("loopexpr",v609,R.list("none"),v612,v613,v614) end
end
R.call(v310,v608,":")
local v615 = R.call(v320,v608)
R.set(v608,R.num("2"),true)
do return R.list("loopexpr","loop",R.list("none"),R.list(),R.list(),v615) end

end
return R.None
end end
error("no matching clause for parse_loop_expr") end)
v293["parse_loop_expr"] = v350
v351 = R.fn("parse_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v616 = R.patternArg(A,K,0,"ps")

do
local v617 = R.list()
if v356 then
do return v617 end
end
if R.call(v308,v616,"}") then
do return v617 end
end
while true do
if v356 then
break
end
local v618 = R.call(v302,v616)
local v619 = R.get(v618,R.num("1"))
local v620 = R.list()
while ((R.bin("==",R.get(v618,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v619),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v619,R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v620,R.call(v338,v616))
if R.call(v308,v616,";") then
do local unused = R["None"] end
end
v618 = R.assign(v618,R.call(v302,v616))
v619 = R.assign(v619,R.get(v618,R.num("1")))
end
if R.bin(">",R.call(P["len"],v620),R.num("0")) then
if (R.bin("==",R.get(v618,R.num("0")),"name") and R.bin("==",R.call(v305,v616),":=")) then
R.call(v307,v616)
R.call(v307,v616)
R.call(P["push_back"],v617,R.list("decl",v619,R.list("decorate",v620,R.call(v342,v616))))
else
R.call(v300,"expected decorated declaration in closure")
end
elseif R.bin("==",R.get(v618,R.num("0")),"doc") then
R.call(v307,v616)
elseif R.bin("==",v619,"return") then
R.call(v307,v616)
if (R.bin("==",R.call(v303,v616),"}") or R.bin("==",R.call(v303,v616),";")) then
R.call(P["push_back"],v617,R.list("return",R.list("none")))
else
R.call(P["push_back"],v617,R.list("return",R.call(v342,v616)))
end
elseif R.bin("==",v619,"break") then
R.call(v307,v616)
if (R.bin("==",R.call(v303,v616),"}") or R.bin("==",R.call(v303,v616),";")) then
R.call(P["push_back"],v617,R.list("break"))
else
R.call(P["push_back"],v617,R.list("break_value",R.call(v342,v616)))
end
elseif (R.bin("==",R.get(v618,R.num("0")),"name") and R.bin("==",R.call(v305,v616),":=")) then
R.call(v307,v616)
R.call(v307,v616)
R.call(P["push_back"],v617,R.list("decl",v619,R.call(v342,v616)))
elseif R.call(v339,v616) then
local v621 = R.call(v342,v616)
R.call(v310,v616,"<-")
local v622 = R.call(v342,v616)
R.call(P["push_back"],v617,R.list("send",v621,v622))
else
local v623 = R.call(v342,v616)
if R.bin("==",R.call(v303,v616),"=") then
R.call(v307,v616)
R.call(P["push_back"],v617,R.list("assign",v623,R.call(v342,v616)))
else
R.call(P["push_back"],v617,R.list("expr",v623))
end
end
if R.call(v308,v616,"}") then
break
end
R.call(v310,v616,";")
if R.call(v308,v616,"}") then
break
end
end
do return v617 end

end
return R.None
end end
error("no matching clause for parse_closure_body") end)
v293["parse_closure_body"] = v351
v352 = R.fn("parse_primary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v624 = R.patternArg(A,K,0,"ps")

do
if v356 then
do return R.list("none") end
end
local v625 = R.call(v302,v624)
local v626 = R.get(v625,R.num("0"))
local v627 = R.get(v625,R.num("1"))
if (((R.bin("==",v626,"nl") or R.bin("==",v626,"eof")) or R.bin("==",v626,"indent")) or R.bin("==",v626,"dedent")) then
R.call(v300,R.bin("+","unexpected token ",R.call(v309,v624)))
do return R.list("none") end
end
if R.bin("==",v627,"if") then
do return R.call(v348,v624) end
end
if R.bin("==",v627,"match") then
do return R.call(v349,v624) end
end
if (((R.bin("==",v627,"loop") or R.bin("==",v627,"while")) or R.bin("==",v627,"for")) or R.bin("==",v627,"efor")) then
do return R.call(v350,v624,v627) end
end
if R.bin("==",v627,"{") then
R.call(v307,v624)
local v628 = R.list()
local v629 = R.list()
R.call(v346,v624,v628,v629)
do return R.list("maplit","",v628,v629) end
end
if ((R.bin("==",v626,"name") and R.bin("==",R.call(v305,v624),"%")) and R.bin("==",R.get(R.call(v306,v624,R.num("2")),R.num("1")),"{")) then
R.call(v307,v624)
R.call(v307,v624)
R.call(v307,v624)
local v630 = R.list()
local v631 = R.list()
R.call(v346,v624,v630,v631)
do return R.list("maplit",v627,v630,v631) end
end
if R.bin("==",v627,"(") then
R.call(v307,v624)
if R.call(v308,v624,")") then
do return R.list("tuple",R.list()) end
end
local v632 = R.call(v342,v624)
if R.call(v308,v624,")") then
do return v632 end
end
R.call(v310,v624,",")
local v633 = R.list(v632)
while true do
if R.call(v308,v624,")") then
break
end
R.call(P["push_back"],v633,R.call(v342,v624))
if R.call(v308,v624,",") then
if R.call(v308,v624,")") then
break
end
else
R.call(v310,v624,")")
break
end
end
do return R.list("tuple",v633) end
end
if R.bin("==",v627,"[") then
R.call(v307,v624)
local v634 = R.list()
if (not R.call(v308,v624,"]")) then
while true do
R.call(P["push_back"],v634,R.call(v342,v624))
if R.call(v308,v624,",") then
if R.call(v308,v624,"]") then
break
end
else
R.call(v310,v624,"]")
break
end
end
end
do return R.list("list",v634) end
end
if (R.bin("==",v627,"|") or R.bin("==",v627,"||")) then
R.call(v307,v624)
local v635 = R.list()
local v636 = R.list()
local v637 = R.list()
if R.bin("==",v627,"|") then
local v638 = R.call(v329,v624)
v635 = R.assign(v635,R.get(v638,R.num("0")))
v636 = R.assign(v636,R.get(v638,R.num("1")))
v637 = R.assign(v637,R.get(v638,R.num("2")))
end
while R.bin("==",R.call(v304,v624),"nl") do
R.call(v307,v624)
end
R.call(v310,v624,"{")
local v639 = R.call(v351,v624)
do return R.list("closure",v635,v639,v636,v637) end
end
R.call(v307,v624)
if R.bin("==",v626,"num") then
do return R.list("num",v627) end
end
if R.bin("==",v626,"str") then
do return R.list("str",v627) end
end
if (R.bin("==",v627,"true") or R.bin("==",v627,"false")) then
do return R.list("bool",v627) end
end
if R.bin("==",v627,"None") then
do return R.list("none") end
end
if R.bin("==",v626,"atom") then
local v640 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v627,R.num("2"),R.call(P["len"],v627))
do return R.list("atom",v640) end
end
if R.bin("==",v626,"name") then
do return R.list("var",v627) end
end
R.call(v300,R.bin("+","unexpected token ",R.call(v309,v624)))
do return R.list("none") end

end
return R.None
end end
error("no matching clause for parse_primary") end)
v293["parse_primary"] = v352
end
local v641 = {__module=true}
do
local v642 = ""
local v643 = false
local v644
v644 = R.fn("set_lex_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v645 = R.patternArg(A,K,0,"name")

do
v642 = R.assign(v642,v645)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_lex_file") end)
v641["set_lex_file"] = v644
local v646
v646 = R.fn("is_letter",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v647 = R.patternArg(A,K,0,"c")

do
do return (((R.bin(">=",v647,R.num("65")) and R.bin("<=",v647,R.num("90"))) or (R.bin(">=",v647,R.num("97")) and R.bin("<=",v647,R.num("122")))) or R.bin("==",v647,R.num("95"))) end

end
return R.None
end end
error("no matching clause for is_letter") end)
v641["is_letter"] = v646
local v648
v648 = R.fn("is_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v649 = R.patternArg(A,K,0,"c")

do
do return (R.bin(">=",v649,R.num("48")) and R.bin("<=",v649,R.num("57"))) end

end
return R.None
end end
error("no matching clause for is_digit") end)
v641["is_digit"] = v648
local v650
v650 = R.fn("is_space",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v651 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v651,R.num("32")) or R.bin("==",v651,R.num("9"))) end

end
return R.None
end end
error("no matching clause for is_space") end)
v641["is_space"] = v650
local v652
v652 = R.fn("is_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v653 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v653,R.num("10")) or R.bin("==",v653,R.num("13"))) end

end
return R.None
end end
error("no matching clause for is_newline") end)
v641["is_newline"] = v652
local v654
v654 = R.fn("newline_len",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","i","n"},false,false) then
local v655 = R.patternArg(A,K,0,"src")
local v656 = R.patternArg(A,K,1,"i")
local v657 = R.patternArg(A,K,2,"n")

do
if (((R.bin("<=",v656,v657) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v655,v656),R.num("13"))) and R.bin("<=",R.bin("+",v656,R.num("1")),v657)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v655,R.bin("+",v656,R.num("1"))),R.num("10"))) then
do return R.num("2") end
end
do return R.num("1") end

end
return R.None
end end
error("no matching clause for newline_len") end)
v641["newline_len"] = v654
local v658
v658 = R.fn("lex_line_starts",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v659 = R.patternArg(A,K,0,"src")

do
local v660 = R.list(R.num("1"))
local v661 = R.num("1")
local v662 = R.call(P["len"],v659)
while R.bin("<=",v661,v662) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v659,v661),R.num("10")) then
R.call(P["push_back"],v660,R.bin("+",v661,R.num("1")))
end
v661 = R.assign(v661,R.bin("+",v661,R.num("1")))
end
do return v660 end

end
return R.None
end end
error("no matching clause for lex_line_starts") end)
v641["lex_line_starts"] = v658
local v663
v663 = R.fn("lex_line_col",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st","pos"},false,false) then
local v664 = R.patternArg(A,K,0,"st")
local v665 = R.patternArg(A,K,1,"pos")

do
local v666 = R.get(v664,R.num("7"))
local v667 = R.num("0")
local v668 = R.bin("-",R.call(P["len"],v666),R.num("1"))
while R.bin("<",v667,v668) do
local v669 = R.bin("/",R.bin("+",R.bin("+",v667,v668),R.num("1")),R.num("2"))
v669 = R.assign(v669,R.bin("-",v669,R.bin("%",v669,R.num("1"))))
if R.bin("<=",R.get(v666,v669),v665) then
v667 = R.assign(v667,v669)
else
v668 = R.assign(v668,R.bin("-",v669,R.num("1")))
end
end
do return R.list(R.bin("+",v667,R.num("1")),R.bin("+",R.bin("-",v665,R.get(v666,v667)),R.num("1"))) end

end
return R.None
end end
error("no matching clause for lex_line_col") end)
v641["lex_line_col"] = v663
local v670
v670 = R.fn("push_token",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st","kind","text","pos"},false,false) then
local v671 = R.patternArg(A,K,0,"st")
local v672 = R.patternArg(A,K,1,"kind")
local v673 = R.patternArg(A,K,2,"text")
local v674 = R.patternArg(A,K,3,"pos")

do
local v675 = R.call(v663,v671,v674)
R.call(P["push_back"],R.get(v671,R.num("5")),R.list(v672,v673,R.get(v675,R.num("0")),R.get(v675,R.num("1"))))
do return R["None"] end

end
return R.None
end end
error("no matching clause for push_token") end)
v641["push_token"] = v670
local v676
v676 = R.fn("lex_fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","pos","msg"},false,false) then
local v677 = R.patternArg(A,K,0,"src")
local v678 = R.patternArg(A,K,1,"pos")
local v679 = R.patternArg(A,K,2,"msg")

do
local v680 = R.num("1")
local v681 = R.num("1")
local v682 = R.num("1")
while (R.bin("<",v682,v678) and R.bin("<=",v682,R.call(P["len"],v677))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v677,v682),R.num("10")) then
v680 = R.assign(v680,R.bin("+",v680,R.num("1")))
v681 = R.assign(v681,R.num("1"))
else
v681 = R.assign(v681,R.bin("+",v681,R.num("1")))
end
v682 = R.assign(v682,R.bin("+",v682,R.num("1")))
end
R.call(v293["add_diagnostic"],v642,v680,v681,v679)
v643 = R.assign(v643,true)
do return R["None"] end

end
return R.None
end end
error("no matching clause for lex_fail") end)
v641["lex_fail"] = v676
local v683
v683 = R.fn("lex_at_line_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v684 = R.patternArg(A,K,0,"st")

do
if ((not R.get(v684,R.num("3"))) or R.bin("!=",R.get(v684,R.num("4")),R.num("0"))) then
do return true end
end
local v685 = R.get(v684,R.num("0"))
local v686 = R.get(v684,R.num("2"))
local v687 = R.get(v684,R.num("1"))
local v688 = R.num("0")
while (R.bin("<=",v687,v686) and R.call(v650,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v685,v687))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v685,v687),R.num("9")) then
v688 = R.assign(v688,R.bin("+",v688,R.num("4")))
else
v688 = R.assign(v688,R.bin("+",v688,R.num("1")))
end
v687 = R.assign(v687,R.bin("+",v687,R.num("1")))
end
if R.bin(">",v687,v686) then
R.set(v684,R.num("1"),v687)
do return false end
end
local v689 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v685,v687)
if R.call(v652,v689) then
v687 = R.assign(v687,R.bin("+",v687,R.call(v654,v685,v687,v686)))
R.set(v684,R.num("1"),v687)
do return false end
end
if ((R.bin("==",v689,R.num("47")) and R.bin("<=",R.bin("+",v687,R.num("1")),v686)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v685,R.bin("+",v687,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v687,v686) and (not R.call(v652,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v685,v687)))) do
v687 = R.assign(v687,R.bin("+",v687,R.num("1")))
end
R.set(v684,R.num("1"),v687)
do return false end
end
local v690 = R.get(v684,R.num("6"))
local v691 = R.get(v690,R.bin("-",R.call(P["len"],v690),R.num("1")))
if R.bin(">",v688,v691) then
local v692 = R.get(v684,R.num("5"))
local v693 = R.bin("-",R.call(P["len"],v692),R.num("1"))
while (R.bin(">=",v693,R.num("0")) and R.bin("==",R.get(R.get(v692,v693),R.num("0")),"nl")) do
v693 = R.assign(v693,R.bin("-",v693,R.num("1")))
end
if (R.bin(">=",v693,R.num("0")) and (R.bin("==",R.get(R.get(v692,v693),R.num("1")),"|") or R.bin("==",R.get(R.get(v692,v693),R.num("1")),"||"))) then
R.set(v684,R.num("1"),v687)
R.set(v684,R.num("3"),false)
do return true end
end
R.call(P["push_back"],v690,v688)
R.call(v670,v684,"indent","",v687)
elseif R.bin("<",v688,v691) then
while (R.bin(">",R.call(P["len"],v690),R.num("1")) and R.bin("<",v688,R.get(v690,R.bin("-",R.call(P["len"],v690),R.num("1"))))) do
R.call(P["remove"],v690,R.bin("-",R.call(P["len"],v690),R.num("1")))
R.call(v670,v684,"dedent","",v687)
end
end
R.set(v684,R.num("1"),v687)
R.set(v684,R.num("3"),false)
do return true end

end
return R.None
end end
error("no matching clause for lex_at_line_start") end)
v641["lex_at_line_start"] = v683
local v694
v694 = R.fn("scan_one",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v695 = R.patternArg(A,K,0,"st")

do
local v696 = R.get(v695,R.num("0"))
local v697 = R.get(v695,R.num("2"))
local v698 = R.get(v695,R.num("1"))
local v699 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v698)
if R.call(v650,v699) then
R.set(v695,R.num("1"),R.bin("+",v698,R.num("1")))
do return R["None"] end
end
if R.call(v652,v699) then
if R.bin("==",R.get(v695,R.num("4")),R.num("0")) then
R.call(v670,v695,"nl","\n",v698)
R.set(v695,R.num("3"),true)
end
R.set(v695,R.num("1"),R.bin("+",v698,R.call(v654,v696,v698,v697)))
do return R["None"] end
end
if ((R.bin("==",v699,R.num("47")) and R.bin("<=",R.bin("+",v698,R.num("1")),v697)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v698,R.num("1"))),R.num("47"))) then
local v700 = v698
while (R.bin("<=",v700,v697) and (not R.call(v652,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v700)))) do
v700 = R.assign(v700,R.bin("+",v700,R.num("1")))
end
R.set(v695,R.num("1"),v700)
do return R["None"] end
end
if ((R.bin("==",v699,R.num("47")) and R.bin("<=",R.bin("+",v698,R.num("1")),v697)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v698,R.num("1"))),R.num("42"))) then
local v701 = R.bin("+",v698,R.num("2"))
while (R.bin("<=",R.bin("+",v701,R.num("1")),v697) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v701),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v701,R.num("1"))),R.num("47"))))) do
v701 = R.assign(v701,R.bin("+",v701,R.num("1")))
end
if R.bin(">",R.bin("+",v701,R.num("1")),v697) then
R.call(v676,v696,v698,"unterminated block comment")
do return R["None"] end
end
R.set(v695,R.num("1"),R.bin("+",v701,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v699,R.num("40")) and R.bin("<=",R.bin("+",v698,R.num("2")),v697)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v698,R.num("1"))),R.num("42"))) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v698,R.num("2"))),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v698,R.num("2"))),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v698,R.num("2"))),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v698,R.num("2"))),R.num("13")))) then
local v702 = R.bin("+",v698,R.num("2"))
while (R.bin("<=",R.bin("+",v702,R.num("1")),v697) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v702),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v702,R.num("1"))),R.num("41"))))) do
v702 = R.assign(v702,R.bin("+",v702,R.num("1")))
end
if R.bin(">",R.bin("+",v702,R.num("1")),v697) then
R.call(v676,v696,v698,"unterminated doc comment")
do return R["None"] end
end
R.call(v670,v695,"doc",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v696,R.bin("+",v698,R.num("2")),R.bin("-",v702,R.num("1"))),v698)
R.set(v695,R.num("1"),R.bin("+",v702,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v699,R.num("34")) and R.bin("<=",R.bin("+",v698,R.num("2")),v697)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v698,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v698,R.num("2"))),R.num("34"))) then
local v703 = R.bin("+",v698,R.num("3"))
local v704 = false
while R.bin("<=",R.bin("+",v703,R.num("2")),v697) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v703),R.num("92")) then
v703 = R.assign(v703,R.bin("+",v703,R.num("2")))
elseif ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v703),R.num("34")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v703,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v703,R.num("2"))),R.num("34"))) then
v703 = R.assign(v703,R.bin("+",v703,R.num("3")))
v704 = R.assign(v704,true)
break
else
v703 = R.assign(v703,R.bin("+",v703,R.num("1")))
end
end
if (not v704) then
R.call(v676,v696,v698,"unterminated multiline string")
do return R["None"] end
end
R.call(v670,v695,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v696,v698,R.bin("-",v703,R.num("1"))),v698)
R.set(v695,R.num("1"),v703)
do return R["None"] end
end
if R.bin("==",v699,R.num("34")) then
local v705 = R.bin("+",v698,R.num("1"))
local v706 = false
while R.bin("<=",v705,v697) do
local v707 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v705)
if R.bin("==",v707,R.num("92")) then
v705 = R.assign(v705,R.bin("+",v705,R.num("2")))
elseif R.bin("==",v707,R.num("34")) then
v705 = R.assign(v705,R.bin("+",v705,R.num("1")))
v706 = R.assign(v706,true)
break
else
v705 = R.assign(v705,R.bin("+",v705,R.num("1")))
end
end
if (not v706) then
R.call(v676,v696,v698,"unterminated string")
do return R["None"] end
end
R.call(v670,v695,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v696,v698,R.bin("-",v705,R.num("1"))),v698)
R.set(v695,R.num("1"),v705)
do return R["None"] end
end
if R.bin("==",v699,R.num("96")) then
local v708 = R.bin("+",v698,R.num("1"))
while (R.bin("<=",v708,v697) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v708),R.num("96"))) do
v708 = R.assign(v708,R.bin("+",v708,R.num("1")))
end
if R.bin(">",v708,v697) then
R.call(v676,v696,v698,"unterminated raw string")
do return R["None"] end
end
v708 = R.assign(v708,R.bin("+",v708,R.num("1")))
R.call(v670,v695,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v696,v698,R.bin("-",v708,R.num("1"))),v698)
R.set(v695,R.num("1"),v708)
do return R["None"] end
end
if R.call(v648,v699) then
local v709 = v698
while (R.bin("<=",v709,v697) and R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v709))) do
v709 = R.assign(v709,R.bin("+",v709,R.num("1")))
end
if ((R.bin("<=",R.bin("+",v709,R.num("1")),v697) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v709),R.num("46"))) and R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v709,R.num("1"))))) then
v709 = R.assign(v709,R.bin("+",v709,R.num("1")))
while (R.bin("<=",v709,v697) and R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v709))) do
v709 = R.assign(v709,R.bin("+",v709,R.num("1")))
end
end
if (R.bin("<=",v709,v697) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v709),R.num("101")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v709),R.num("69")))) then
local v710 = R.bin("+",v709,R.num("1"))
if (R.bin("<=",v710,v697) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v710),R.num("43")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v710),R.num("45")))) then
v710 = R.assign(v710,R.bin("+",v710,R.num("1")))
end
if (R.bin("<=",v710,v697) and R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v710))) then
v709 = R.assign(v709,v710)
while (R.bin("<=",v709,v697) and R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v709))) do
v709 = R.assign(v709,R.bin("+",v709,R.num("1")))
end
end
end
R.call(v670,v695,"num",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v696,v698,R.bin("-",v709,R.num("1"))),v698)
R.set(v695,R.num("1"),v709)
do return R["None"] end
end
if ((R.bin("==",v699,R.num("64")) and R.bin("<=",R.bin("+",v698,R.num("1")),v697)) and R.call(v646,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v698,R.num("1"))))) then
local v711 = R.bin("+",v698,R.num("1"))
while (R.bin("<=",v711,v697) and (R.call(v646,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v711)) or R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v711)))) do
v711 = R.assign(v711,R.bin("+",v711,R.num("1")))
end
R.call(v670,v695,"atom",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v696,v698,R.bin("-",v711,R.num("1"))),v698)
R.set(v695,R.num("1"),v711)
do return R["None"] end
end
if ((R.bin("==",v699,R.num("36")) and R.bin("<=",R.bin("+",v698,R.num("1")),v697)) and R.call(v646,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,R.bin("+",v698,R.num("1"))))) then
local v712 = R.bin("+",v698,R.num("1"))
while (R.bin("<=",v712,v697) and (R.call(v646,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v712)) or R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v712)))) do
v712 = R.assign(v712,R.bin("+",v712,R.num("1")))
end
R.call(v670,v695,"name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v696,v698,R.bin("-",v712,R.num("1"))),v698)
R.set(v695,R.num("1"),v712)
do return R["None"] end
end
if R.call(v646,v699) then
local v713 = v698
while (R.bin("<=",v713,v697) and (R.call(v646,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v713)) or R.call(v648,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v696,v713)))) do
v713 = R.assign(v713,R.bin("+",v713,R.num("1")))
end
R.call(v670,v695,"name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v696,v698,R.bin("-",v713,R.num("1"))),v698)
R.set(v695,R.num("1"),v713)
do return R["None"] end
end
local v714 = ""
if R.bin("<=",R.bin("+",v698,R.num("2")),v697) then
v714 = R.assign(v714,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v696,v698,R.bin("+",v698,R.num("2"))))
end
if R.bin("==",v714,"...") then
R.call(v670,v695,"op",v714,v698)
R.set(v695,R.num("1"),R.bin("+",v698,R.num("3")))
do return R["None"] end
end
local v715 = ""
if R.bin("<=",R.bin("+",v698,R.num("1")),v697) then
v715 = R.assign(v715,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v696,v698,R.bin("+",v698,R.num("1"))))
end
if ((((((((((((((R.bin("==",v715,":=") or R.bin("==",v715,"=>")) or R.bin("==",v715,"==")) or R.bin("==",v715,"!=")) or R.bin("==",v715,">=")) or R.bin("==",v715,"<=")) or R.bin("==",v715,"&&")) or R.bin("==",v715,"||")) or R.bin("==",v715,"->")) or R.bin("==",v715,"<-")) or R.bin("==",v715,"..")) or R.bin("==",v715,"**")) or R.bin("==",v715,"<>")) or R.bin("==",v715,"::")) or R.bin("==",v715,"\\\\")) then
R.call(v670,v695,"op",v715,v698)
R.set(v695,R.num("1"),R.bin("+",v698,R.num("2")))
do return R["None"] end
end
local v716 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v696,v698,v698)
if ((R.bin("==",v716,"(") or R.bin("==",v716,"[")) or R.bin("==",v716,"{")) then
R.set(v695,R.num("4"),R.bin("+",R.get(v695,R.num("4")),R.num("1")))
elseif ((R.bin("==",v716,")") or R.bin("==",v716,"]")) or R.bin("==",v716,"}")) then
R.set(v695,R.num("4"),R.bin("-",R.get(v695,R.num("4")),R.num("1")))
end
R.call(v670,v695,"op",v716,v698)
R.set(v695,R.num("1"),R.bin("+",v698,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for scan_one") end)
v641["scan_one"] = v694
local v717
v717 = R.fn("lex",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v718 = R.patternArg(A,K,0,"src")

do
v643 = R.assign(v643,false)
v718 = R.assign(v718,R.call(v23["expand_macros"],v718))
local v719 = R.list(v718,R.num("1"),R.call(P["len"],v718),true,R.num("0"),R.list(),R.list(R.num("0")),R.call(v658,v718))
while (R.bin("<=",R.get(v719,R.num("1")),R.get(v719,R.num("2"))) and (not v643)) do
local v720 = R.call(v683,v719)
if ((v720 and R.bin("<=",R.get(v719,R.num("1")),R.get(v719,R.num("2")))) and (not v643)) then
R.call(v694,v719)
end
end
if v643 then
do return R.list(R.list("eof","",R.num("1"),R.num("1"))) end
end
local v721 = R.get(v719,R.num("5"))
if (R.bin("==",R.call(P["len"],v721),R.num("0")) or R.bin("!=",R.get(R.get(v721,R.bin("-",R.call(P["len"],v721),R.num("1"))),R.num("0")),"nl")) then
R.call(v670,v719,"nl","\n",R.bin("+",R.get(v719,R.num("2")),R.num("1")))
end
local v722 = R.get(v719,R.num("6"))
while R.bin(">",R.call(P["len"],v722),R.num("1")) do
R.call(P["remove"],v722,R.bin("-",R.call(P["len"],v722),R.num("1")))
R.call(v670,v719,"dedent","",R.bin("+",R.get(v719,R.num("2")),R.num("1")))
end
R.call(v670,v719,"eof","",R.bin("+",R.get(v719,R.num("2")),R.num("1")))
do return v721 end

end
return R.None
end end
error("no matching clause for lex") end)
v641["lex"] = v717
end
local v723 = {__module=true}
do
local v724
local v725
local v726
local v727
local v728
local v729
local v730
local v731
local v732
v724 = R.fn("module_loaded",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v733 = R.patternArg(A,K,0,"root")
local v734 = R.patternArg(A,K,1,"ctx")

do
for v735 in R.iter(R.get(v734,R.num("3"))) do
if true then
local v736 = v735

if R.bin("==",R.get(v736,R.num("0")),v733) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loaded") end)
v723["module_loaded"] = v724
v725 = R.fn("module_loading",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v737 = R.patternArg(A,K,0,"root")
local v738 = R.patternArg(A,K,1,"ctx")

do
for v739 in R.iter(R.get(v738,R.num("13"))) do
if true then
local v740 = v739

if R.bin("==",v740,v737) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loading") end)
v723["module_loading"] = v725
v726 = R.fn("read_module_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir"},false,false) then
local v741 = R.patternArg(A,K,0,"root")
local v742 = R.patternArg(A,K,1,"dir")

do
local v743 = R.bin("+",R.bin("+",R.bin("+",v742,"/"),v741),".simp")
local v744 = R.call(P["read_file"],v743)
if (not R.call(P["is_err"],v744)) then
do return R.list(R.call(P["unwrap"],v744),v743) end
end
local v745 = R.bin("+",R.bin("+",R.bin("+",v742,"/"),v741),"/mod.simp")
local v746 = R.call(P["read_file"],v745)
if R.call(P["is_err"],v746) then
R.call(v293["fail"],R.bin("+",R.bin("+",R.bin("+","missing module ",v741),": "),R.call(R["str"],R.call(P["unwrap_err"],v746))))
end
do return R.list(R.call(P["unwrap"],v746),v745) end

end
return R.None
end end
error("no matching clause for read_module_source") end)
v723["read_module_source"] = v726
v727 = R.fn("collect_inline_mods",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v747 = R.patternArg(A,K,0,"stmts")
local v748 = R.patternArg(A,K,1,"out")

do
for v749 in R.iter(v747) do
if true then
local v750 = v749

if R.bin("==",R.get(v750,R.num("0")),"mod") then
R.call(P["push_back"],v748,R.get(v750,R.num("1")))
R.call(v727,R.get(v750,R.num("2")),v748)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_inline_mods") end)
v723["collect_inline_mods"] = v727
v728 = R.fn("name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v751 = R.patternArg(A,K,0,"items")
local v752 = R.patternArg(A,K,1,"want")

do
for v753 in R.iter(v751) do
if true then
local v754 = v753

if R.bin("==",v754,v752) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for name_in_list") end)
v723["name_in_list"] = v728
v729 = R.fn("load_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir","ctx"},false,false) then
local v755 = R.patternArg(A,K,0,"root")
local v756 = R.patternArg(A,K,1,"dir")
local v757 = R.patternArg(A,K,2,"ctx")

do
if R.call(v724,v755,v757) then
do return R["None"] end
end
if R.call(v725,v755,v757) then
R.call(v293["fail"],R.bin("+","import cycle at module ",v755))
end
R.call(P["push_back"],R.get(v757,R.num("13")),v755)
local v758 = R.call(v726,v755,v756)
local v759 = R.get(v758,R.num("0"))
R.call(v641["set_lex_file"],R.get(v758,R.num("1")))
R.call(v293["set_source_file"],R.get(v758,R.num("1")))
local v760 = R.call(v641["lex"],v759)
local v761 = R.list(v760,R.num("0"),false,R.list())
local v762 = R.call(v293["parse_program"],v761)
R.call(v732,v762,v756,v757)
R.call(P["remove"],R.get(v757,R.num("13")),R.bin("-",R.call(P["len"],R.get(v757,R.num("13"))),R.num("1")))
R.call(P["push_back"],R.get(v757,R.num("3")),R.list(v755,v762,v759))
do return R["None"] end

end
return R.None
end end
error("no matching clause for load_module") end)
v723["load_module"] = v729
v730 = R.fn("package_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v763 = R.patternArg(A,K,0,"root")
local v764 = R.patternArg(A,K,1,"ctx")

do
if R.bin("<=",R.call(P["len"],v764),R.num("14")) then
do return false end
end
do return R.call(v728,R.get(v764,R.num("14")),v763) end

end
return R.None
end end
error("no matching clause for package_root") end)
v723["package_root"] = v730
v731 = R.fn("resolve_uses_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx","inline_names"},false,false) then
local v765 = R.patternArg(A,K,0,"stmts")
local v766 = R.patternArg(A,K,1,"dir")
local v767 = R.patternArg(A,K,2,"ctx")
local v768 = R.patternArg(A,K,3,"inline_names")

do
for v769 in R.iter(v765) do
if true then
local v770 = v769

if R.bin("==",R.get(v770,R.num("0")),"use") then
local v771 = R.get(v770,R.num("1"))
if R.bin(">",R.call(P["len"],v771),R.num("0")) then
local v772 = R.get(R.get(v771,R.num("0")),R.num("1"))
if ((R.bin("!=",v772,"FunTools") and (not R.call(v728,v768,v772))) and (not R.call(v730,v772,v767))) then
R.call(v729,v772,v766,v767)
end
end
elseif R.bin("==",R.get(v770,R.num("0")),"mod") then
R.call(v731,R.get(v770,R.num("2")),v766,v767,v768)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses_with") end)
v723["resolve_uses_with"] = v731
v732 = R.fn("resolve_uses",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx"},false,false) then
local v773 = R.patternArg(A,K,0,"stmts")
local v774 = R.patternArg(A,K,1,"dir")
local v775 = R.patternArg(A,K,2,"ctx")

do
local v776 = R.list()
R.call(v727,v773,v776)
R.call(v731,v773,v774,v775,v776)
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses") end)
v723["resolve_uses"] = v732
end
local v777 = {__module=true}
do
local v778
local v779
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
v778 = R.fn("in_type_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v797 = R.patternArg(A,K,0,"items")
local v798 = R.patternArg(A,K,1,"want")

do
for v799 in R.iter(v797) do
if true then
local v800 = v799

if R.bin("==",v800,v798) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_type_list") end)
v777["in_type_list"] = v778
v779 = R.fn("type_starts_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v801 = R.patternArg(A,K,0,"s")

do
do return (R.bin(">",R.call(P["len"],v801),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v801,R.num("1"),R.num("1")),"'")) end

end
return R.None
end end
error("no matching clause for type_starts_quote") end)
v777["type_starts_quote"] = v779
v780 = R.fn("type_text_slice",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","start","stop"},false,false) then
local v802 = R.patternArg(A,K,0,"items")
local v803 = R.patternArg(A,K,1,"start")
local v804 = R.patternArg(A,K,2,"stop")

do
local v805 = R.list()
local v806 = v803
while (R.bin("<",v806,v804) and R.bin("<",v806,R.call(P["len"],v802))) do
R.call(P["push_back"],v805,R.get(v802,v806))
v806 = R.assign(v806,R.bin("+",v806,R.num("1")))
end
do return v805 end

end
return R.None
end end
error("no matching clause for type_text_slice") end)
v777["type_text_slice"] = v780
v781 = R.fn("normalize_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens"},false,false) then
local v807 = R.patternArg(A,K,0,"tokens")

do
local v808 = R.list()
local v809 = R.num("0")
while R.bin("<",v809,R.call(P["len"],v807)) do
local v810 = R.get(v807,v809)
if ((R.bin("==",v810,"'") and R.bin("<",R.bin("+",v809,R.num("1")),R.call(P["len"],v807))) and R.bin("!=",R.get(v807,R.bin("+",v809,R.num("1"))),"(")) then
R.call(P["push_back"],v808,R.bin("+","'",R.get(v807,R.bin("+",v809,R.num("1")))))
v809 = R.assign(v809,R.bin("+",v809,R.num("2")))
else
R.call(P["push_back"],v808,v810)
v809 = R.assign(v809,R.bin("+",v809,R.num("1")))
end
end
do return v808 end

end
return R.None
end end
error("no matching clause for normalize_type_tokens") end)
v777["normalize_type_tokens"] = v781
v782 = R.fn("find_type_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"aliases","name"},false,false) then
local v811 = R.patternArg(A,K,0,"aliases")
local v812 = R.patternArg(A,K,1,"name")

do
for v813 in R.iter(v811) do
if true then
local v814 = v813

if R.bin("==",R.get(v814,R.num("0")),v812) then
do return v814 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for find_type_alias") end)
v777["find_type_alias"] = v782
v783 = R.fn("alias_param_index",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","tok"},false,false) then
local v815 = R.patternArg(A,K,0,"params")
local v816 = R.patternArg(A,K,1,"tok")

do
local v817 = R.num("0")
while R.bin("<",v817,R.call(P["len"],v815)) do
if R.bin("==",R.get(v815,v817),v816) then
do return v817 end
end
v817 = R.assign(v817,R.bin("+",v817,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for alias_param_index") end)
v777["alias_param_index"] = v783
v784 = R.fn("type_quote_arg",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v818 = R.patternArg(A,K,0,"body")

do
if R.bin("==",R.call(P["len"],v818),R.num("0")) then
do return R.list() end
end
local v819 = false
local v820 = R.num("0")
for v821 in R.iter(v818) do
if true then
local v822 = v821

if (R.bin("==",v822,"(") or R.bin("==",v822,"[")) then
v820 = R.assign(v820,R.bin("+",v820,R.num("1")))
elseif (R.bin("==",v822,")") or R.bin("==",v822,"]")) then
v820 = R.assign(v820,R.bin("-",v820,R.num("1")))
elseif (R.bin("==",v822,"|") and R.bin("==",v820,R.num("0"))) then
v819 = R.assign(v819,true)
end
end end
if (v819 or R.bin("==",R.get(v818,R.num("0")),"(")) then
local v823 = R.list("'","(")
for v824 in R.iter(v818) do
if true then
local v825 = v824

R.call(P["push_back"],v823,v825)
end end
R.call(P["push_back"],v823,")")
do return v823 end
end
if R.call(v779,R.get(v818,R.num("0"))) then
do return v818 end
end
local v826 = R.list(R.bin("+","'",R.get(v818,R.num("0"))))
local v827 = R.num("1")
while R.bin("<",v827,R.call(P["len"],v818)) do
R.call(P["push_back"],v826,R.get(v818,v827))
v827 = R.assign(v827,R.bin("+",v827,R.num("1")))
end
do return v826 end

end
return R.None
end end
error("no matching clause for type_quote_arg") end)
v777["type_quote_arg"] = v784
v785 = R.fn("type_group_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","open_at"},false,false) then
local v828 = R.patternArg(A,K,0,"tokens")
local v829 = R.patternArg(A,K,1,"open_at")

do
local v830 = R.num("0")
local v831 = v829
while R.bin("<",v831,R.call(P["len"],v828)) do
if R.bin("==",R.get(v828,v831),"(") then
v830 = R.assign(v830,R.bin("+",v830,R.num("1")))
elseif R.bin("==",R.get(v828,v831),")") then
v830 = R.assign(v830,R.bin("-",v830,R.num("1")))
if R.bin("==",v830,R.num("0")) then
do return v831 end
end
end
v831 = R.assign(v831,R.bin("+",v831,R.num("1")))
end
do return R.bin("-",R.call(P["len"],v828),R.num("1")) end

end
return R.None
end end
error("no matching clause for type_group_end") end)
v777["type_group_end"] = v785
v786 = R.fn("expand_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars","depth"},false,false) then
local v832 = R.patternArg(A,K,0,"tokens")
local v833 = R.patternArg(A,K,1,"aliases")
local v834 = R.patternArg(A,K,2,"vars")
local v835 = R.patternArg(A,K,3,"depth")

do
if (R.bin(">",v835,R.num("32")) or R.bin("==",R.call(P["len"],v833),R.num("0"))) then
do return v832 end
end
local v836 = R.list()
local v837 = R.num("0")
while R.bin("<",v837,R.call(P["len"],v832)) do
local v838 = R.get(v832,v837)
if ((R.bin("==",v838,"'") and R.bin("<",R.bin("+",v837,R.num("1")),R.call(P["len"],v832))) and R.bin("==",R.get(v832,R.bin("+",v837,R.num("1"))),"(")) then
local v839 = R.call(v785,v832,R.bin("+",v837,R.num("1")))
local v840 = R.call(v780,v832,R.bin("+",v837,R.num("2")),v839)
R.call(P["push_back"],v836,"'")
R.call(P["push_back"],v836,"(")
for v841 in R.iter(R.call(v786,v840,v833,v834,R.bin("+",v835,R.num("1")))) do
if true then
local v842 = v841

R.call(P["push_back"],v836,v842)
end end
R.call(P["push_back"],v836,")")
v837 = R.assign(v837,R.bin("+",v839,R.num("1")))
elseif (R.call(v779,v838) and R.bin(">",R.call(P["len"],v838),R.num("1"))) then
local v843 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v838,R.num("2"),R.call(P["len"],v838))
local v844 = R.list()
if (not R.call(v778,v834,v843)) then
v844 = R.assign(v844,R.call(v782,v833,v843))
end
if (R.bin(">",R.call(P["len"],v844),R.num("0")) and R.bin("==",R.call(P["len"],R.get(v844,R.num("1"))),R.num("0"))) then
local v845 = R.call(v786,R.get(v844,R.num("2")),v833,v834,R.bin("+",v835,R.num("1")))
for v846 in R.iter(R.call(v784,v845)) do
if true then
local v847 = v846

R.call(P["push_back"],v836,v847)
end end
v837 = R.assign(v837,R.bin("+",v837,R.num("1")))
else
R.call(P["push_back"],v836,v838)
v837 = R.assign(v837,R.bin("+",v837,R.num("1")))
end
else
local v848 = R.call(v782,v833,v838)
if R.bin("==",R.call(P["len"],v848),R.num("0")) then
R.call(P["push_back"],v836,v838)
v837 = R.assign(v837,R.bin("+",v837,R.num("1")))
elseif R.bin("==",R.call(P["len"],R.get(v848,R.num("1"))),R.num("0")) then
for v849 in R.iter(R.call(v786,R.get(v848,R.num("2")),v833,v834,R.bin("+",v835,R.num("1")))) do
if true then
local v850 = v849

R.call(P["push_back"],v836,v850)
end end
v837 = R.assign(v837,R.bin("+",v837,R.num("1")))
else
local v851 = R.call(P["len"],R.get(v848,R.num("1")))
local v852 = R.list()
local v853 = R.bin("+",v837,R.num("1"))
while (R.bin("<",R.call(P["len"],v852),v851) and R.bin("<",v853,R.call(P["len"],v832))) do
if ((R.bin("==",R.get(v832,v853),"'") and R.bin("<",R.bin("+",v853,R.num("1")),R.call(P["len"],v832))) and R.bin("==",R.get(v832,R.bin("+",v853,R.num("1"))),"(")) then
local v854 = R.call(v785,v832,R.bin("+",v853,R.num("1")))
R.call(P["push_back"],v852,R.call(v780,v832,v853,R.bin("+",v854,R.num("1"))))
v853 = R.assign(v853,R.bin("+",v854,R.num("1")))
else
R.call(P["push_back"],v852,R.list(R.get(v832,v853)))
v853 = R.assign(v853,R.bin("+",v853,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v852),v851) then
local v855 = R.list()
for v856 in R.iter(R.get(v848,R.num("2"))) do
if true then
local v857 = v856

local v858 = R.call(v783,R.get(v848,R.num("1")),v857)
if R.bin(">=",v858,R.num("0")) then
for v859 in R.iter(R.call(v786,R.get(v852,v858),v833,v834,R.bin("+",v835,R.num("1")))) do
if true then
local v860 = v859

R.call(P["push_back"],v855,v860)
end end
else
R.call(P["push_back"],v855,v857)
end
end end
for v861 in R.iter(R.call(v786,v855,v833,v834,R.bin("+",v835,R.num("1")))) do
if true then
local v862 = v861

R.call(P["push_back"],v836,v862)
end end
v837 = R.assign(v837,v853)
else
R.call(P["push_back"],v836,v838)
v837 = R.assign(v837,R.bin("+",v837,R.num("1")))
end
end
end
end
do return v836 end

end
return R.None
end end
error("no matching clause for expand_type_tokens") end)
v777["expand_type_tokens"] = v786
v787 = R.fn("ts_peek",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v863 = R.patternArg(A,K,0,"ts")

do
local v864 = R.get(v863,R.num("0"))
local v865 = R.get(v863,R.num("1"))
if R.bin("<",v865,R.call(P["len"],v864)) then
do return R.get(v864,v865) end
end
do return "" end

end
return R.None
end end
error("no matching clause for ts_peek") end)
v777["ts_peek"] = v787
v788 = R.fn("ts_next",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v866 = R.patternArg(A,K,0,"ts")

do
local v867 = R.call(v787,v866)
R.set(v866,R.num("1"),R.bin("+",R.get(v866,R.num("1")),R.num("1")))
do return v867 end

end
return R.None
end end
error("no matching clause for ts_next") end)
v777["ts_next"] = v788
v789 = R.fn("parse_type_union",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v868 = R.patternArg(A,K,0,"ts")

do
local v869 = R.list(R.call(v790,v868,R.call(v788,v868)))
while R.bin("==",R.call(v787,v868),"|") do
R.call(v788,v868)
R.call(P["push_back"],v869,R.call(v790,v868,R.call(v788,v868)))
end
if R.bin("==",R.call(P["len"],v869),R.num("1")) then
do return R.get(v869,R.num("0")) end
end
do return R.list("type","|",v869,R.list()) end

end
return R.None
end end
error("no matching clause for parse_type_union") end)
v777["parse_type_union"] = v789
v790 = R.fn("parse_type_from",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts","first"},false,false) then
local v870 = R.patternArg(A,K,0,"ts")
local v871 = R.patternArg(A,K,1,"first")

do
local v872 = R.list()
local v873 = R.list()
local v874 = (((R.bin("==",v871,"List") or R.bin("==",v871,"Option")) or R.bin("==",v871,"Iterable")) or R.bin("==",v871,"Iterator"))
while R.call(v779,R.call(v787,v870)) do
local v875 = R.call(v788,v870)
local v876 = R.list()
if (R.bin("==",v875,"'") and R.bin("==",R.call(v787,v870),"(")) then
R.call(v788,v870)
v876 = R.assign(v876,R.call(v789,v870))
if R.bin("==",R.call(v787,v870),")") then
R.call(v788,v870)
end
elseif v874 then
v876 = R.assign(v876,R.call(v790,v870,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v875,R.num("2"),R.call(P["len"],v875))))
else
v876 = R.assign(v876,R.list("type",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v875,R.num("2"),R.call(P["len"],v875)),R.list(),R.list()))
end
R.call(P["push_back"],v872,v876)
if v874 then
break
end
end
if R.bin("==",R.call(v787,v870),"%") then
R.call(v788,v870)
if R.bin("==",R.call(v787,v870),"{") then
R.call(v788,v870)
end
while (R.bin("!=",R.call(v787,v870),"}") and R.bin("!=",R.call(v787,v870),"")) do
R.call(P["push_back"],v873,R.call(v788,v870))
if R.bin("==",R.call(v787,v870),",") then
R.call(v788,v870)
end
end
if R.bin("==",R.call(v787,v870),"}") then
R.call(v788,v870)
end
end
if R.bin("==",R.call(v787,v870),"?") then
R.call(v788,v870)
v871 = R.assign(v871,R.bin("+",v871,"?"))
end
do return R.list("type",v871,v872,v873) end

end
return R.None
end end
error("no matching clause for parse_type_from") end)
v777["parse_type_from"] = v790
v791 = R.fn("hex_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v877 = R.patternArg(A,K,0,"n")

do
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v877,R.num("1")),R.bin("+",v877,R.num("1"))) end

end
return R.None
end end
error("no matching clause for hex_digit") end)
v777["hex_digit"] = v791
v792 = R.fn("encode_map_key",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"k"},false,false) then
local v878 = R.patternArg(A,K,0,"k")

do
if R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v878,R.num("1"),R.num("1")),"\"") then
do return v878 end
end
local v879 = "s"
local v880 = R.num("2")
local v881 = R.bin("-",R.call(P["len"],v878),R.num("1"))
while R.bin("<=",v880,v881) do
local v882 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v878,v880)
if (R.bin("==",v882,R.num("92")) and R.bin("<=",R.bin("+",v880,R.num("1")),v881)) then
v880 = R.assign(v880,R.bin("+",v880,R.num("1")))
v882 = R.assign(v882,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v878,v880))
if R.bin("==",v882,R.num("110")) then
v882 = R.assign(v882,R.num("10"))
elseif R.bin("==",v882,R.num("116")) then
v882 = R.assign(v882,R.num("9"))
elseif R.bin("==",v882,R.num("114")) then
v882 = R.assign(v882,R.num("13"))
end
end
local v883 = R.num("0")
local v884 = v882
while R.bin(">=",v884,R.num("16")) do
v884 = R.assign(v884,R.bin("-",v884,R.num("16")))
v883 = R.assign(v883,R.bin("+",v883,R.num("1")))
end
v879 = R.assign(v879,R.bin("+",R.bin("+",v879,R.call(v791,v883)),R.call(v791,v884)))
v880 = R.assign(v880,R.bin("+",v880,R.num("1")))
end
do return v879 end

end
return R.None
end end
error("no matching clause for encode_map_key") end)
v777["encode_map_key"] = v792
v793 = R.fn("encode_type_node",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","vars","is_arg"},false,false) then
local v885 = R.patternArg(A,K,0,"node")
local v886 = R.patternArg(A,K,1,"vars")
local v887 = R.patternArg(A,K,2,"is_arg")

do
local v888 = R.get(v885,R.num("1"))
if (v887 and R.call(v778,v886,R.bin("+","'",v888))) then
do return R.bin("+","'",v888) end
end
local v889 = R.get(v885,R.num("2"))
local v890 = R.get(v885,R.num("3"))
if R.bin(">",R.call(P["len"],v890),R.num("0")) then
local v891 = R.list()
for v892 in R.iter(v890) do
if true then
local v893 = v892

R.call(P["push_back"],v891,R.call(v792,v893))
end end
do return R.bin("+",R.bin("+",R.bin("+",v888,"%{"),R.call(P["join"],v891,",")),"}") end
end
if R.bin("==",R.call(P["len"],v889),R.num("0")) then
do return v888 end
end
local v894 = R.list()
for v895 in R.iter(v889) do
if true then
local v896 = v895

R.call(P["push_back"],v894,R.call(v793,v896,v886,true))
end end
if R.bin("==",v888,"|") then
do return R.call(P["join"],v894,"|") end
end
do return R.bin("+",R.bin("+",R.bin("+",v888,"["),R.call(P["join"],v894,",")),"]") end

end
return R.None
end end
error("no matching clause for encode_type_node") end)
v777["encode_type_node"] = v793
v794 = R.fn("type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v897 = R.patternArg(A,K,0,"tokens")
local v898 = R.patternArg(A,K,1,"aliases")
local v899 = R.patternArg(A,K,2,"vars")

do
local v900 = R.call(v781,v897)
do return R.call(v786,v900,v898,v899,R.num("0")) end

end
return R.None
end end
error("no matching clause for type_tokens") end)
v777["type_tokens"] = v794
v795 = R.fn("type_encode",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v901 = R.patternArg(A,K,0,"tokens")
local v902 = R.patternArg(A,K,1,"aliases")
local v903 = R.patternArg(A,K,2,"vars")

do
local v904 = R.call(v794,v901,v902,v903)
if R.bin("==",R.call(P["len"],v904),R.num("0")) then
do return "" end
end
local v905 = R.list(v904,R.num("0"))
local v906 = R.call(v789,v905)
do return R.call(v793,v906,v903,false) end

end
return R.None
end end
error("no matching clause for type_encode") end)
v777["type_encode"] = v795
v796 = R.fn("type_display",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v907 = R.patternArg(A,K,0,"tokens")
local v908 = R.patternArg(A,K,1,"aliases")
local v909 = R.patternArg(A,K,2,"vars")

do
local v910 = R.call(v794,v907,v908,v909)
do return R.call(P["join"],v910,"") end

end
return R.None
end end
error("no matching clause for type_display") end)
v777["type_display"] = v796
end
local v911 = {__module=true}
do
local v912
local v913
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
v912 = R.fn("builtin_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list("Lua","print","str","Some","Ok","Err","chan","channel","spawn","join","send","recv","receive","close","select","yield","C","cdef","loadlib","cstr","cwd","path_exists","make_dir","remove_tree","list_dir","copy_file","sha256","shell_quote","run_command","filter","map","transform","size","len","empty","all","any","for_each","sum","reduce","fold","collect","enumerate","range","zip","keys","values","at","front","back","capacity","reserve","shrink_to_fit","insert","push_back","push_front","push","append","emplace_back","remove","pop_back","pop_front","pop","erase","clear","resize","extend","assign","slice","swap","reverse","sort","sorted","find_if","find","contains","count","split","join","lower","upper","trim","trim_start","trim_end","starts_with","ends_with","replace","utf8_len","utf8_chars","utf8_slice","is_some","is_none","is_ok","is_err","ok","err","unwrap","unwrap_err","expect","expect_err","unwrap_or","unwrap_or_else","map_err","and_then","or_else","or","ok_or","ok_or_else","is_some_and","is_ok_and","inspect","map_or","map_or_else","flatten","flat_map","filter_map","partition","group_by","unique","take","skip","take_while","skip_while","min_by","max_by","sort_by","index_of","sum_by","entries","has_key","get_or","merge","map_values","put","update","abs","min","max","clamp","floor","ceil","round","gcd","divmod","parse_int","parse_decimal","sqrt","pow","random","random_int","random_seed","cli_args","env","read_file","write_file","read_stdin","exit","path_join","path_dirname","path_basename","path_ext") end

end
return R.None
end end
error("no matching clause for builtin_list") end)
v911["builtin_list"] = v912
v913 = R.fn("in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v969 = R.patternArg(A,K,0,"items")
local v970 = R.patternArg(A,K,1,"want")

do
for v971 in R.iter(v969) do
if true then
local v972 = v971

if R.bin("==",v972,v970) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_list") end)
v911["in_list"] = v913
v914 = R.fn("is_builtin",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v973 = R.patternArg(A,K,0,"name")

do
do return R.call(v913,R.call(v912),v973) end

end
return R.None
end end
error("no matching clause for is_builtin") end)
v911["is_builtin"] = v914
v915 = R.fn("builtin_ref",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v974 = R.patternArg(A,K,0,"name")

do
if (((((((((((((((((((((((((((R.bin("==",v974,"Lua") or R.bin("==",v974,"print")) or R.bin("==",v974,"str")) or R.bin("==",v974,"Some")) or R.bin("==",v974,"Ok")) or R.bin("==",v974,"Err")) or R.bin("==",v974,"chan")) or R.bin("==",v974,"channel")) or R.bin("==",v974,"spawn")) or R.bin("==",v974,"send")) or R.bin("==",v974,"recv")) or R.bin("==",v974,"receive")) or R.bin("==",v974,"close")) or R.bin("==",v974,"select")) or R.bin("==",v974,"yield")) or R.bin("==",v974,"C")) or R.bin("==",v974,"cdef")) or R.bin("==",v974,"loadlib")) or R.bin("==",v974,"cstr")) or R.bin("==",v974,"cwd")) or R.bin("==",v974,"path_exists")) or R.bin("==",v974,"make_dir")) or R.bin("==",v974,"remove_tree")) or R.bin("==",v974,"list_dir")) or R.bin("==",v974,"copy_file")) or R.bin("==",v974,"sha256")) or R.bin("==",v974,"shell_quote")) or R.bin("==",v974,"run_command")) then
do return R.bin("+",R.bin("+","R[",R.call(v935,v974)),"]") end
end
do return R.bin("+",R.bin("+","P[",R.call(v935,v974)),"]") end

end
return R.None
end end
error("no matching clause for builtin_ref") end)
v911["builtin_ref"] = v915
v916 = R.fn("is_user_fn",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v975 = R.patternArg(A,K,0,"name")
local v976 = R.patternArg(A,K,1,"ctx")

do
do return R.call(v913,R.get(v976,R.num("0")),v975) end

end
return R.None
end end
error("no matching clause for is_user_fn") end)
v911["is_user_fn"] = v916
v917 = R.fn("add_local_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"out","name"},false,false) then
local v977 = R.patternArg(A,K,0,"out")
local v978 = R.patternArg(A,K,1,"name")

do
if (not R.call(v913,v977,v978)) then
R.call(P["push_back"],v977,v978)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_local_name") end)
v911["add_local_name"] = v917
v918 = R.fn("collect_pat_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","out"},false,false) then
local v979 = R.patternArg(A,K,0,"pat")
local v980 = R.patternArg(A,K,1,"out")

do
local v981 = R.get(v979,R.num("0"))
if R.bin("==",v981,"pann") then
R.call(v918,R.get(v979,R.num("1")),v980)
elseif R.bin("==",v981,"pvar") then
R.call(v917,v980,R.get(v979,R.num("1")))
elseif R.bin("==",v981,"plist") then
for v982 in R.iter(R.get(v979,R.num("1"))) do
if true then
local v983 = v982

R.call(v918,v983,v980)
end end
for v984 in R.iter(R.get(v979,R.num("2"))) do
if true then
local v985 = v984

R.call(v918,v985,v980)
end end
elseif R.bin("==",v981,"ptag") then
for v986 in R.iter(R.get(v979,R.num("2"))) do
if true then
local v987 = v986

R.call(v918,v987,v980)
end end
elseif R.bin("==",v981,"ptuple") then
for v988 in R.iter(R.get(v979,R.num("1"))) do
if true then
local v989 = v988

R.call(v918,v989,v980)
end end
elseif R.bin("==",v981,"pmap") then
for v990 in R.iter(R.get(v979,R.num("2"))) do
if true then
local v991 = v990

R.call(v919,v991,v980)
end end
for v992 in R.iter(R.get(v979,R.num("3"))) do
if true then
local v993 = v992

R.call(v918,v993,v980)
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_pat_locals") end)
v911["collect_pat_locals"] = v918
v919 = R.fn("collect_expr_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","out"},false,false) then
local v994 = R.patternArg(A,K,0,"node")
local v995 = R.patternArg(A,K,1,"out")

do
local v996 = R.get(v994,R.num("0"))
if R.bin("==",v996,"closure") then
for v997 in R.iter(R.get(v994,R.num("1"))) do
if true then
local v998 = v997

R.call(v918,v998,v995)
end end
if (R.bin(">",R.call(P["len"],v994),R.num("3")) and R.bin(">",R.call(P["len"],R.get(v994,R.num("3"))),R.num("0"))) then
R.call(v918,R.get(v994,R.num("3")),v995)
end
if (R.bin(">",R.call(P["len"],v994),R.num("4")) and R.bin(">",R.call(P["len"],R.get(v994,R.num("4"))),R.num("0"))) then
R.call(v918,R.get(v994,R.num("4")),v995)
end
R.call(v920,R.get(v994,R.num("2")),v995)
elseif R.bin("==",v996,"decorate") then
for v999 in R.iter(R.get(v994,R.num("1"))) do
if true then
local v1000 = v999

R.call(v919,v1000,v995)
end end
R.call(v919,R.get(v994,R.num("2")),v995)
elseif R.bin("==",v996,"ifexpr") then
for v1001 in R.iter(R.get(v994,R.num("1"))) do
if true then
local v1002 = v1001

R.call(v919,R.get(v1002,R.num("0")),v995)
R.call(v920,R.get(v1002,R.num("1")),v995)
end end
R.call(v920,R.get(v994,R.num("2")),v995)
elseif R.bin("==",v996,"matchexpr") then
for v1003 in R.iter(R.get(v994,R.num("1"))) do
if true then
local v1004 = v1003

R.call(v919,v1004,v995)
end end
for v1005 in R.iter(R.get(v994,R.num("2"))) do
if true then
local v1006 = v1005

R.call(v918,R.get(v1006,R.num("0")),v995)
for v1007 in R.iter(R.get(v1006,R.num("1"))) do
if true then
local v1008 = v1007

R.call(v919,v1008,v995)
end end
R.call(v920,R.get(v1006,R.num("2")),v995)
end end
elseif R.bin("==",v996,"loopexpr") then
R.call(v919,R.get(v994,R.num("2")),v995)
if R.bin(">",R.call(P["len"],R.get(v994,R.num("3"))),R.num("0")) then
R.call(v918,R.get(v994,R.num("3")),v995)
end
if R.bin(">",R.call(P["len"],R.get(v994,R.num("4"))),R.num("0")) then
R.call(v919,R.get(v994,R.num("4")),v995)
end
R.call(v920,R.get(v994,R.num("5")),v995)
elseif R.bin("==",v996,"call") then
R.call(v919,R.get(v994,R.num("1")),v995)
for v1009 in R.iter(R.get(v994,R.num("2"))) do
if true then
local v1010 = v1009

R.call(v919,v1010,v995)
end end
elseif R.bin("==",v996,"field") then
R.call(v919,R.get(v994,R.num("1")),v995)
elseif R.bin("==",v996,"index") then
R.call(v919,R.get(v994,R.num("1")),v995)
R.call(v919,R.get(v994,R.num("2")),v995)
elseif (R.bin("==",v996,"list") or R.bin("==",v996,"tuple")) then
for v1011 in R.iter(R.get(v994,R.num("1"))) do
if true then
local v1012 = v1011

R.call(v919,v1012,v995)
end end
elseif R.bin("==",v996,"maplit") then
for v1013 in R.iter(R.get(v994,R.num("2"))) do
if true then
local v1014 = v1013

R.call(v919,v1014,v995)
end end
for v1015 in R.iter(R.get(v994,R.num("3"))) do
if true then
local v1016 = v1015

R.call(v919,v1016,v995)
end end
elseif R.bin("==",v996,"unary") then
R.call(v919,R.get(v994,R.num("2")),v995)
elseif R.bin("==",v996,"binary") then
R.call(v919,R.get(v994,R.num("2")),v995)
R.call(v919,R.get(v994,R.num("3")),v995)
elseif R.bin("==",v996,"propagate") then
R.call(v919,R.get(v994,R.num("1")),v995)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_expr_locals") end)
v911["collect_expr_locals"] = v919
v920 = R.fn("collect_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v1017 = R.patternArg(A,K,0,"stmts")
local v1018 = R.patternArg(A,K,1,"out")

do
for v1019 in R.iter(v1017) do
if true then
local v1020 = v1019

local v1021 = R.get(v1020,R.num("0"))
if R.bin("==",v1021,"decl") then
R.call(v917,v1018,R.get(v1020,R.num("1")))
R.call(v919,R.get(v1020,R.num("2")),v1018)
elseif R.bin("==",v1021,"decl_typed") then
R.call(v917,v1018,R.get(v1020,R.num("1")))
R.call(v919,R.get(v1020,R.num("3")),v1018)
elseif R.bin("==",v1021,"destructure") then
R.call(v918,R.get(v1020,R.num("1")),v1018)
R.call(v919,R.get(v1020,R.num("2")),v1018)
elseif R.bin("==",v1021,"labeled") then
R.call(v920,R.get(v1020,R.num("2")),v1018)
elseif R.bin("==",v1021,"assign") then
if R.bin("==",R.get(R.get(v1020,R.num("1")),R.num("0")),"var") then
R.call(v917,v1018,R.get(R.get(v1020,R.num("1")),R.num("1")))
end
R.call(v919,R.get(v1020,R.num("2")),v1018)
elseif R.bin("==",v1021,"expr") then
R.call(v919,R.get(v1020,R.num("1")),v1018)
elseif R.bin("==",v1021,"return") then
R.call(v919,R.get(v1020,R.num("1")),v1018)
elseif R.bin("==",v1021,"break_value") then
R.call(v919,R.get(v1020,R.num("1")),v1018)
elseif R.bin("==",v1021,"send") then
R.call(v919,R.get(v1020,R.num("1")),v1018)
R.call(v919,R.get(v1020,R.num("2")),v1018)
elseif R.bin("==",v1021,"go") then
R.call(v919,R.get(v1020,R.num("1")),v1018)
elseif R.bin("==",v1021,"yield") then
R.call(v919,R.get(v1020,R.num("1")),v1018)
elseif R.bin("==",v1021,"select") then
for v1022 in R.iter(R.get(v1020,R.num("1"))) do
if true then
local v1023 = v1022

if R.bin("==",R.get(v1023,R.num("0")),"recv") then
if R.bin("!=",R.get(v1023,R.num("1")),"") then
R.call(v917,v1018,R.get(v1023,R.num("1")))
end
R.call(v919,R.get(v1023,R.num("2")),v1018)
R.call(v920,R.get(v1023,R.num("3")),v1018)
elseif R.bin("==",R.get(v1023,R.num("0")),"send") then
R.call(v919,R.get(v1023,R.num("1")),v1018)
R.call(v919,R.get(v1023,R.num("2")),v1018)
R.call(v920,R.get(v1023,R.num("3")),v1018)
else
R.call(v920,R.get(v1023,R.num("1")),v1018)
end
end end
elseif R.bin("==",v1021,"if") then
for v1024 in R.iter(R.get(v1020,R.num("1"))) do
if true then
local v1025 = v1024

R.call(v919,R.get(v1025,R.num("0")),v1018)
R.call(v920,R.get(v1025,R.num("1")),v1018)
end end
R.call(v920,R.get(v1020,R.num("2")),v1018)
elseif R.bin("==",v1021,"while") then
R.call(v919,R.get(v1020,R.num("1")),v1018)
R.call(v920,R.get(v1020,R.num("2")),v1018)
elseif R.bin("==",v1021,"for") then
R.call(v918,R.get(v1020,R.num("1")),v1018)
R.call(v919,R.get(v1020,R.num("2")),v1018)
R.call(v920,R.get(v1020,R.num("3")),v1018)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_stmt_locals") end)
v911["collect_stmt_locals"] = v920
v921 = R.fn("copy_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v1026 = R.patternArg(A,K,0,"items")

do
local v1027 = R.list()
for v1028 in R.iter(v1026) do
if true then
local v1029 = v1028

R.call(P["push_back"],v1027,v1029)
end end
do return v1027 end

end
return R.None
end end
error("no matching clause for copy_list") end)
v911["copy_list"] = v921
v922 = R.fn("ctx_extra",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","idx"},false,false) then
local v1030 = R.patternArg(A,K,0,"ctx")
local v1031 = R.patternArg(A,K,1,"idx")

do
if R.bin(">",R.call(P["len"],v1030),v1031) then
do return R.get(v1030,v1031) end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ctx_extra") end)
v911["ctx_extra"] = v922
v923 = R.fn("var_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1032 = R.patternArg(A,K,0,"name")

do
if (R.bin(">",R.call(P["len"],v1032),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1032,R.num("1"),R.num("1")),"$")) then
do return R.bin("+","priv_",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1032,R.num("2"),R.call(P["len"],v1032))) end
end
do return v1032 end

end
return R.None
end end
error("no matching clause for var_name") end)
v911["var_name"] = v923
v924 = R.fn("is_private_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1033 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">",R.call(P["len"],v1033),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1033,R.num("1"),R.num("1")),"$")) end

end
return R.None
end end
error("no matching clause for is_private_name") end)
v911["is_private_name"] = v924
v925 = R.fn("lookup_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1034 = R.patternArg(A,K,0,"ctx")
local v1035 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v1034),R.num("10")) then
do return "" end
end
local v1036 = R.get(v1034,R.num("10"))
local v1037 = R.bin("-",R.call(P["len"],v1036),R.num("1"))
while R.bin(">=",v1037,R.num("0")) do
if R.bin("==",R.get(R.get(v1036,v1037),R.num("0")),v1035) then
do return R.get(R.get(v1036,v1037),R.num("1")) end
end
v1037 = R.assign(v1037,R.bin("-",v1037,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for lookup_binding") end)
v911["lookup_binding"] = v925
v926 = R.fn("add_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v1038 = R.patternArg(A,K,0,"ctx")
local v1039 = R.patternArg(A,K,1,"name")
local v1040 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v1038,R.num("10")),R.list(v1039,v1040))
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_binding") end)
v911["add_binding"] = v926
v927 = R.fn("prealloc_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1041 = R.patternArg(A,K,0,"ctx")
local v1042 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v1041),R.num("12")) then
do return "" end
end
for v1043 in R.iter(R.get(v1041,R.num("12"))) do
if true then
local v1044 = v1043

if R.bin("==",R.get(v1044,R.num("0")),v1042) then
do return R.get(v1044,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for prealloc_get") end)
v911["prealloc_get"] = v927
v928 = R.fn("prealloc_add",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v1045 = R.patternArg(A,K,0,"ctx")
local v1046 = R.patternArg(A,K,1,"name")
local v1047 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v1045,R.num("12")),R.list(v1046,v1047))
do return R["None"] end

end
return R.None
end end
error("no matching clause for prealloc_add") end)
v911["prealloc_add"] = v928
v929 = R.fn("fresh_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v1048 = R.patternArg(A,K,0,"ctx")
local v1049 = R.patternArg(A,K,1,"prefix")

do
local v1050 = R.get(v1048,R.num("11"))
local v1051 = R.get(v1050,R.num("0"))
R.set(v1050,R.num("0"),R.bin("+",v1051,R.num("1")))
do return R.bin("+",R.bin("+","_",v1049),R.call(R["str"],v1051)) end

end
return R.None
end end
error("no matching clause for fresh_name") end)
v911["fresh_name"] = v929
v930 = R.fn("child_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","extra"},false,false) then
local v1052 = R.patternArg(A,K,0,"ctx")
local v1053 = R.patternArg(A,K,1,"extra")

do
local v1054 = R.call(v921,R.call(v922,v1052,R.num("5")))
for v1055 in R.iter(v1053) do
if true then
local v1056 = v1055

R.call(v917,v1054,v1056)
end end
local v1057 = R.call(v921,R.call(v922,v1052,R.num("6")))
do return R.list(R.get(v1052,R.num("0")),R.get(v1052,R.num("1")),R.get(v1052,R.num("2")),R.get(v1052,R.num("3")),R.get(v1052,R.num("4")),v1054,v1057,R.call(v921,R.call(v922,v1052,R.num("7"))),R.call(v921,R.call(v922,v1052,R.num("8"))),R.call(v921,R.call(v922,v1052,R.num("9"))),R.call(v921,R.call(v922,v1052,R.num("10"))),R.call(v922,v1052,R.num("11")),R.call(v921,R.call(v922,v1052,R.num("12")))) end

end
return R.None
end end
error("no matching clause for child_ctx") end)
v911["child_ctx"] = v930
v931 = R.fn("child_label_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v1058 = R.patternArg(A,K,0,"ctx")
local v1059 = R.patternArg(A,K,1,"label")

do
local v1060 = R.call(v921,R.call(v922,v1058,R.num("6")))
R.call(P["push_back"],v1060,v1059)
local v1061 = R.call(v921,R.call(v922,v1058,R.num("5")))
do return R.list(R.get(v1058,R.num("0")),R.get(v1058,R.num("1")),R.get(v1058,R.num("2")),R.get(v1058,R.num("3")),R.get(v1058,R.num("4")),v1061,v1060,R.call(v921,R.call(v922,v1058,R.num("7"))),R.call(v921,R.call(v922,v1058,R.num("8"))),R.call(v921,R.call(v922,v1058,R.num("9"))),R.call(v921,R.call(v922,v1058,R.num("10"))),R.call(v922,v1058,R.num("11")),R.call(v921,R.call(v922,v1058,R.num("12")))) end

end
return R.None
end end
error("no matching clause for child_label_ctx") end)
v911["child_label_ctx"] = v931
v932 = R.fn("label_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v1062 = R.patternArg(A,K,0,"ctx")
local v1063 = R.patternArg(A,K,1,"label")

do
if R.bin("<=",R.call(P["len"],v1062),R.num("6")) then
do return false end
end
for v1064 in R.iter(R.get(v1062,R.num("6"))) do
if true then
local v1065 = v1064

if R.bin("==",v1065,v1063) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_present") end)
v911["label_present"] = v932
v933 = R.fn("alias_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v1066 = R.patternArg(A,K,0,"name")
local v1067 = R.patternArg(A,K,1,"ctx")

do
for v1068 in R.iter(R.get(v1067,R.num("4"))) do
if true then
local v1069 = v1068

if R.bin("==",R.get(v1069,R.num("0")),v1066) then
do return R.get(v1069,R.num("1")) end
end
end end
for v1070 in R.iter(R.get(v1067,R.num("1"))) do
if true then
local v1071 = v1070

if R.bin("==",R.get(v1071,R.num("0")),v1066) then
do return R.get(v1071,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for alias_target") end)
v911["alias_target"] = v933
v934 = R.fn("module_field_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","field","ctx"},false,false) then
local v1072 = R.patternArg(A,K,0,"root")
local v1073 = R.patternArg(A,K,1,"field")
local v1074 = R.patternArg(A,K,2,"ctx")

do
for v1075 in R.iter(R.get(v1074,R.num("2"))) do
if true then
local v1076 = v1075

if R.bin("==",R.get(v1076,R.num("0")),v1072) then
if R.call(v913,R.get(v1076,R.num("1")),v1073) then
do return R.bin("+",R.bin("+",R.bin("+","simp_",v1072),"__"),v1073) end
end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for module_field_target") end)
v911["module_field_target"] = v934
v935 = R.fn("lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1077 = R.patternArg(A,K,0,"s")

do
local v1078 = R.list()
R.call(P["push_back"],v1078,"\"")
local v1079 = R.num("1")
local v1080 = R.call(P["len"],v1077)
while R.bin("<=",v1079,v1080) do
local v1081 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1077,v1079)
if R.bin("==",v1081,R.num("34")) then
R.call(P["push_back"],v1078,"\\\"")
elseif R.bin("==",v1081,R.num("92")) then
R.call(P["push_back"],v1078,"\\\\")
elseif R.bin("==",v1081,R.num("10")) then
R.call(P["push_back"],v1078,"\\n")
elseif R.bin("==",v1081,R.num("13")) then
R.call(P["push_back"],v1078,"\\r")
elseif R.bin("==",v1081,R.num("9")) then
R.call(P["push_back"],v1078,"\\t")
else
R.call(P["push_back"],v1078,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1077,v1079,v1079))
end
v1079 = R.assign(v1079,R.bin("+",v1079,R.num("1")))
end
R.call(P["push_back"],v1078,"\"")
do return R.call(P["join"],v1078,"") end

end
return R.None
end end
error("no matching clause for lua_quote") end)
v911["lua_quote"] = v935
v936 = R.fn("trim_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1082 = R.patternArg(A,K,0,"s")

do
local v1083 = R.num("1")
local v1084 = R.call(P["len"],v1082)
while (R.bin("<=",v1083,v1084) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1082,v1083),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1082,v1083),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1082,v1083),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1082,v1083),R.num("13")))) do
v1083 = R.assign(v1083,R.bin("+",v1083,R.num("1")))
end
while (R.bin(">=",v1084,v1083) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1082,v1084),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1082,v1084),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1082,v1084),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1082,v1084),R.num("13")))) do
v1084 = R.assign(v1084,R.bin("-",v1084,R.num("1")))
end
if R.bin("<",v1084,v1083) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1082,v1083,v1084) end

end
return R.None
end end
error("no matching clause for trim_text") end)
v911["trim_text"] = v936
v937 = R.fn("interpolation_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","open_at","last"},false,false) then
local v1085 = R.patternArg(A,K,0,"raw")
local v1086 = R.patternArg(A,K,1,"open_at")
local v1087 = R.patternArg(A,K,2,"last")

do
local v1088 = R.num("1")
local v1089 = R.bin("+",v1086,R.num("1"))
local v1090 = R.num("0")
while R.bin("<=",v1089,v1087) do
local v1091 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1085,v1089)
if R.bin("!=",v1090,R.num("0")) then
if R.bin("==",v1091,R.num("92")) then
v1089 = R.assign(v1089,R.bin("+",v1089,R.num("2")))
elseif R.bin("==",v1091,v1090) then
v1090 = R.assign(v1090,R.num("0"))
v1089 = R.assign(v1089,R.bin("+",v1089,R.num("1")))
else
v1089 = R.assign(v1089,R.bin("+",v1089,R.num("1")))
end
elseif (R.bin("==",v1091,R.num("34")) or R.bin("==",v1091,R.num("96"))) then
v1090 = R.assign(v1090,v1091)
v1089 = R.assign(v1089,R.bin("+",v1089,R.num("1")))
elseif R.bin("==",v1091,R.num("123")) then
v1088 = R.assign(v1088,R.bin("+",v1088,R.num("1")))
v1089 = R.assign(v1089,R.bin("+",v1089,R.num("1")))
elseif R.bin("==",v1091,R.num("125")) then
v1088 = R.assign(v1088,R.bin("-",v1088,R.num("1")))
if R.bin("==",v1088,R.num("0")) then
do return v1089 end
end
v1089 = R.assign(v1089,R.bin("+",v1089,R.num("1")))
else
v1089 = R.assign(v1089,R.bin("+",v1089,R.num("1")))
end
end
R.call(v293["fail"],"unterminated string interpolation")
do return v1087 end

end
return R.None
end end
error("no matching clause for interpolation_end") end)
v911["interpolation_end"] = v937
v938 = R.fn("normalize_triple_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v1092 = R.patternArg(A,K,0,"body")

do
local v1093 = false
local v1094 = R.num("1")
local v1095 = R.call(P["len"],v1092)
while R.bin("<=",v1094,v1095) do
local v1096 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1092,v1094)
if (R.bin("==",v1096,R.num("10")) or R.bin("==",v1096,R.num("13"))) then
v1093 = R.assign(v1093,true)
end
v1094 = R.assign(v1094,R.bin("+",v1094,R.num("1")))
end
local v1097 = R.list()
local v1098 = R.num("1")
local v1099 = R.num("1")
while true do
local v1100 = v1098
while (R.bin("<=",v1100,v1095) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1092,v1100),R.num("10"))) do
v1100 = R.assign(v1100,R.bin("+",v1100,R.num("1")))
end
local v1101 = R.bin("-",v1100,R.num("1"))
if (R.bin(">=",v1101,v1098) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1092,v1101),R.num("13"))) then
v1101 = R.assign(v1101,R.bin("-",v1101,R.num("1")))
end
local v1102 = v1098
if v1093 then
local v1103 = v1098
while (R.bin("<=",v1103,v1101) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1092,v1103),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1092,v1103),R.num("9")))) do
v1103 = R.assign(v1103,R.bin("+",v1103,R.num("1")))
end
if (R.bin("<=",v1103,v1101) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1092,v1103),R.num("124"))) then
v1102 = R.assign(v1102,R.bin("+",v1103,R.num("1")))
end
end
R.call(P["push_back"],v1097,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1092,v1102,v1101))
if R.bin(">",v1100,v1095) then
break
end
R.call(P["push_back"],v1097,"\n")
v1098 = R.assign(v1098,R.bin("+",v1100,R.num("1")))
end
do return R.call(P["join"],v1097,"") end

end
return R.None
end end
error("no matching clause for normalize_triple_content") end)
v911["normalize_triple_content"] = v938
v939 = R.fn("cg_string_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"content","ctx"},false,false) then
local v1104 = R.patternArg(A,K,0,"content")
local v1105 = R.patternArg(A,K,1,"ctx")

do
local v1106 = R.call(P["len"],v1104)
local v1107 = R.list()
local v1108 = R.list()
local v1109 = R.num("1")
while R.bin("<=",v1109,v1106) do
local v1110 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1104,v1109)
if R.bin("==",v1110,R.num("92")) then
if R.bin(">",R.bin("+",v1109,R.num("1")),v1106) then
R.call(v293["fail"],"unterminated string escape")
end
local v1111 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1104,R.bin("+",v1109,R.num("1")))
if R.bin("==",v1111,R.num("110")) then
R.call(P["push_back"],v1108,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("10")))
elseif R.bin("==",v1111,R.num("116")) then
R.call(P["push_back"],v1108,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("9")))
elseif R.bin("==",v1111,R.num("114")) then
R.call(P["push_back"],v1108,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("13")))
elseif ((((((R.bin("==",v1111,R.num("92")) or R.bin("==",v1111,R.num("34"))) or R.bin("==",v1111,R.num("39"))) or R.bin("==",v1111,R.num("123"))) or R.bin("==",v1111,R.num("125"))) or R.bin("==",v1111,R.num("36"))) or R.bin("==",v1111,R.num("35"))) then
R.call(P["push_back"],v1108,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v1111))
else
R.call(v293["fail"],R.bin("+","invalid string escape near ",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1104,v1109,R.bin("+",v1109,R.num("1")))))
end
v1109 = R.assign(v1109,R.bin("+",v1109,R.num("2")))
elseif (R.bin("==",v1110,R.num("123")) or (((R.bin("==",v1110,R.num("36")) or R.bin("==",v1110,R.num("35"))) and R.bin("<=",R.bin("+",v1109,R.num("1")),v1106)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1104,R.bin("+",v1109,R.num("1"))),R.num("123")))) then
local v1112 = v1109
if (R.bin("==",v1110,R.num("36")) or R.bin("==",v1110,R.num("35"))) then
v1112 = R.assign(v1112,R.bin("+",v1109,R.num("1")))
end
if R.bin(">",R.call(P["len"],v1108),R.num("0")) then
R.call(P["push_back"],v1107,R.call(v935,R.call(P["join"],v1108,"")))
v1108 = R.assign(v1108,R.list())
end
local v1113 = R.call(v937,v1104,v1112,v1106)
local v1114 = R.call(v936,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1104,R.bin("+",v1112,R.num("1")),R.bin("-",v1113,R.num("1"))))
if R.bin("==",v1114,"") then
R.call(v293["fail"],"empty string interpolation")
end
local v1115 = R.call(v641["lex"],v1114)
local v1116 = R.list(v1115,R.num("0"),false,R.list())
local v1117 = R.call(v293["parse_expr"],v1116)
R.call(P["push_back"],v1107,R.bin("+",R.bin("+","R.str(",R.call(v945,v1117,v1105)),")"))
v1109 = R.assign(v1109,R.bin("+",v1113,R.num("1")))
else
R.call(P["push_back"],v1108,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1104,v1109,v1109))
v1109 = R.assign(v1109,R.bin("+",v1109,R.num("1")))
end
end
if R.bin(">",R.call(P["len"],v1108),R.num("0")) then
R.call(P["push_back"],v1107,R.call(v935,R.call(P["join"],v1108,"")))
end
if R.bin("==",R.call(P["len"],v1107),R.num("0")) then
do return "\"\"" end
end
if R.bin("==",R.call(P["len"],v1107),R.num("1")) then
do return R.get(v1107,R.num("0")) end
end
do return R.bin("+",R.bin("+","(",R.call(P["join"],v1107," .. ")),")") end

end
return R.None
end end
error("no matching clause for cg_string_content") end)
v911["cg_string_content"] = v939
v940 = R.fn("cg_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","ctx"},false,false) then
local v1118 = R.patternArg(A,K,0,"raw")
local v1119 = R.patternArg(A,K,1,"ctx")

do
if (R.bin(">=",R.call(P["len"],v1118),R.num("6")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1118,R.num("1"),R.num("3")),"\"\"\"")) then
local v1120 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1118,R.num("4"),R.bin("-",R.call(P["len"],v1118),R.num("3")))
do return R.call(v939,R.call(v938,v1120),v1119) end
end
do return R.call(v939,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1118,R.num("2"),R.bin("-",R.call(P["len"],v1118),R.num("1"))),v1119) end

end
return R.None
end end
error("no matching clause for cg_string") end)
v911["cg_string"] = v940
v941 = R.fn("spaces",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"level"},false,false) then
local v1121 = R.patternArg(A,K,0,"level")

do
local v1122 = R.list()
local v1123 = R.num("0")
while R.bin("<",v1123,v1121) do
R.call(P["push_back"],v1122,"    ")
v1123 = R.assign(v1123,R.bin("+",v1123,R.num("1")))
end
do return R.call(P["join"],v1122,"") end

end
return R.None
end end
error("no matching clause for spaces") end)
v911["spaces"] = v941
v942 = R.fn("cg_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","body","level","ctx"},false,false) then
local v1124 = R.patternArg(A,K,0,"lines")
local v1125 = R.patternArg(A,K,1,"body")
local v1126 = R.patternArg(A,K,2,"level")
local v1127 = R.patternArg(A,K,3,"ctx")

do
local v1128 = R.num("0")
while R.bin("<",v1128,R.call(P["len"],v1125)) do
local v1129 = R.get(v1125,v1128)
if (R.bin("==",v1128,R.bin("-",R.call(P["len"],v1125),R.num("1"))) and R.bin("==",R.get(v1129,R.num("0")),"expr")) then
R.call(P["push_back"],v1124,R.bin("+",R.bin("+",R.bin("+",R.call(v941,v1126),"do return "),R.call(v945,R.get(v1129,R.num("1")),v1127))," end"))
else
R.call(v950,v1124,v1129,v1126,v1127)
end
v1128 = R.assign(v1128,R.bin("+",v1128,R.num("1")))
end
R.call(P["push_back"],v1124,R.bin("+",R.call(v941,v1126),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_closure_body") end)
v911["cg_closure_body"] = v942
v943 = R.fn("cg_closure",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1130 = R.patternArg(A,K,0,"node")
local v1131 = R.patternArg(A,K,1,"ctx")

do
local v1132 = R.get(v1130,R.num("1"))
local v1133 = R.get(v1130,R.num("2"))
local v1134 = R.list()
local v1135 = R.list()
if R.bin(">",R.call(P["len"],v1130),R.num("3")) then
v1134 = R.assign(v1134,R.get(v1130,R.num("3")))
end
if R.bin(">",R.call(P["len"],v1130),R.num("4")) then
v1135 = R.assign(v1135,R.get(v1130,R.num("4")))
end
local v1136 = R.list()
for v1137 in R.iter(v1132) do
if true then
local v1138 = v1137

R.call(v918,v1138,v1136)
end end
if R.bin(">",R.call(P["len"],v1134),R.num("0")) then
R.call(v918,v1134,v1136)
end
if R.bin(">",R.call(P["len"],v1135),R.num("0")) then
R.call(v918,v1135,v1136)
end
R.call(v920,v1133,v1136)
local v1139 = R.call(v930,v1131,v1136)
R.set(v1139,R.num("7"),R.list())
R.set(v1139,R.num("8"),R.list())
local v1140 = R.list()
for v1141 in R.iter(v1132) do
if true then
local v1142 = v1141

R.call(P["push_back"],v1140,R.call(v957,v1142))
end end
local v1143 = R.bin("+",R.bin("+","{",R.call(P["join"],v1140,", ")),"}")
local v1144 = R.list()
local v1145 = R.list()
local v1146 = R.list()
local v1147 = R.num("0")
while R.bin("<",v1147,R.call(P["len"],v1132)) do
local v1148 = R.call(v957,R.get(v1132,v1147))
local v1149 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1147)),", "),v1148),")")
local v1150 = R.call(v958,R.get(v1132,v1147),v1149,v1146,v1139)
if R.bin("!=",R.get(v1150,R.num("0")),"true") then
R.call(P["push_back"],v1144,R.get(v1150,R.num("0")))
end
for v1151 in R.iter(R.get(v1150,R.num("1"))) do
if true then
local v1152 = v1151

R.call(P["push_back"],v1145,v1152)
end end
v1147 = R.assign(v1147,R.bin("+",v1147,R.num("1")))
end
local v1153 = "false"
if R.bin(">",R.call(P["len"],v1134),R.num("0")) then
v1153 = R.assign(v1153,"true")
end
local v1154 = "false"
if R.bin(">",R.call(P["len"],v1135),R.num("0")) then
v1154 = R.assign(v1154,"true")
end
if R.bin(">",R.call(P["len"],v1134),R.num("0")) then
local v1155 = R.call(v958,v1134,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1132))),")"),v1146,v1139)
if R.bin("!=",R.get(v1155,R.num("0")),"true") then
R.call(P["push_back"],v1144,R.get(v1155,R.num("0")))
end
for v1156 in R.iter(R.get(v1155,R.num("1"))) do
if true then
local v1157 = v1156

R.call(P["push_back"],v1145,v1157)
end end
end
if R.bin(">",R.call(P["len"],v1135),R.num("0")) then
local v1158 = R.call(v958,v1135,R.bin("+",R.bin("+","R.patternKeys(K,",v1143),")"),v1146,v1139)
if R.bin("!=",R.get(v1158,R.num("0")),"true") then
R.call(P["push_back"],v1144,R.get(v1158,R.num("0")))
end
for v1159 in R.iter(R.get(v1158,R.num("1"))) do
if true then
local v1160 = v1159

R.call(P["push_back"],v1145,v1160)
end end
end
local v1161 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1143),","),v1153),","),v1154),")")
if R.bin(">",R.call(P["len"],v1144),R.num("0")) then
v1161 = R.assign(v1161,R.bin("+",R.bin("+",v1161," and "),R.call(P["join"],v1144," and ")))
end
local v1162 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v935,"<closure>")),",function(...) local A,K=R.args(...)"))
R.call(P["push_back"],v1162,"    local G={}")
R.call(P["push_back"],v1162,R.bin("+",R.bin("+","    if ",v1161)," then"))
for v1163 in R.iter(v1145) do
if true then
local v1164 = v1163

R.call(P["push_back"],v1162,R.bin("+","        ",v1164))
end end
R.call(v942,v1162,v1133,R.num("3"),v1139)
R.call(P["push_back"],v1162,"    end")
R.call(P["push_back"],v1162,R.bin("+",R.bin("+","    error(",R.call(v935,"no matching clause for <closure>")),")"))
R.call(P["push_back"],v1162,"end)")
do return R.call(P["join"],v1162,"\n") end

end
return R.None
end end
error("no matching clause for cg_closure") end)
v911["cg_closure"] = v943
v944 = R.fn("cg_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args","ctx"},false,false) then
local v1165 = R.patternArg(A,K,0,"args")
local v1166 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1165),R.num("0")) then
do return "" end
end
local v1167 = R.list()
for v1168 in R.iter(v1165) do
if true then
local v1169 = v1168

local v1170 = R.get(v1169,R.num("0"))
if R.bin("==",v1170,"spread") then
R.call(P["push_back"],v1167,R.bin("+",R.bin("+","R.spread(",R.call(v945,R.get(v1169,R.num("1")),v1166)),")"))
elseif R.bin("==",v1170,"kwspread") then
R.call(P["push_back"],v1167,R.bin("+",R.bin("+","R.kw(",R.call(v945,R.get(v1169,R.num("1")),v1166)),")"))
elseif R.bin("==",v1170,"named") then
R.call(P["push_back"],v1167,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.named(",R.call(v935,R.get(v1169,R.num("1")))),", "),R.call(v945,R.get(v1169,R.num("2")),v1166)),")"))
else
R.call(P["push_back"],v1167,R.call(v945,v1169,v1166))
end
end end
do return R.bin("+",", ",R.call(P["join"],v1167,", ")) end

end
return R.None
end end
error("no matching clause for cg_args") end)
v911["cg_args"] = v944
v945 = R.fn("cg_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1171 = R.patternArg(A,K,0,"node")
local v1172 = R.patternArg(A,K,1,"ctx")

do
local v1173 = R.get(v1171,R.num("0"))
if R.bin("==",v1173,"num") then
do return R.bin("+",R.bin("+","R.num(",R.call(v935,R.get(v1171,R.num("1")))),")") end
end
if R.bin("==",v1173,"str") then
local v1174 = R.get(v1171,R.num("1"))
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1174,R.num("1"),R.num("1")),"`") then
local v1175 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1174,R.num("2"),R.bin("-",R.call(P["len"],v1174),R.num("1")))
do return R.call(v935,v1175) end
end
do return R.call(v940,v1174,v1172) end
end
if R.bin("==",v1173,"bool") then
do return R.get(v1171,R.num("1")) end
end
if R.bin("==",v1173,"none") then
do return "R.None" end
end
if R.bin("==",v1173,"atom") then
do return R.bin("+",R.bin("+","R.atom(",R.call(v935,R.get(v1171,R.num("1")))),")") end
end
if R.bin("==",v1173,"var") then
local v1176 = R.get(v1171,R.num("1"))
if (R.bin(">",R.call(P["len"],v1172),R.num("5")) and R.call(v913,R.get(v1172,R.num("5")),v1176)) then
do return R.bin("+","v_",R.call(v923,v1176)) end
end
local v1177 = R.call(v925,v1172,v1176)
if R.bin("!=",v1177,"") then
do return v1177 end
end
local v1178 = R.call(v933,v1176,v1172)
if R.bin("!=",v1178,"") then
do return v1178 end
end
if R.call(v916,v1176,v1172) then
do return R.bin("+","simp_",v1176) end
end
if R.call(v914,v1176) then
do return R.call(v915,v1176) end
end
do return R.bin("+","v_",R.call(v923,v1176)) end
end
if R.bin("==",v1173,"list") then
local v1179 = R.get(v1171,R.num("1"))
local v1180 = R.list()
for v1181 in R.iter(v1179) do
if true then
local v1182 = v1181

R.call(P["push_back"],v1180,R.call(v945,v1182,v1172))
end end
do return R.bin("+",R.bin("+","R.list(",R.call(P["join"],v1180,", ")),")") end
end
if R.bin("==",v1173,"tuple") then
local v1183 = R.get(v1171,R.num("1"))
local v1184 = R.list()
for v1185 in R.iter(v1183) do
if true then
local v1186 = v1185

R.call(P["push_back"],v1184,R.call(v945,v1186,v1172))
end end
do return R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1184,", ")),")") end
end
if R.bin("==",v1173,"propagate") then
do return R.bin("+",R.bin("+","R.propagate(",R.call(v945,R.get(v1171,R.num("1")),v1172)),")") end
end
if R.bin("==",v1173,"receive") then
do return R.bin("+",R.bin("+","(function(v) if v==nil then return R.None end return v end)(R.recv(",R.call(v945,R.get(v1171,R.num("1")),v1172)),"))") end
end
if R.bin("==",v1173,"decorate") then
local v1187 = R.call(v945,R.get(v1171,R.num("2")),v1172)
local v1188 = R.get(v1171,R.num("1"))
local v1189 = R.bin("-",R.call(P["len"],v1188),R.num("1"))
while R.bin(">=",v1189,R.num("0")) do
v1187 = R.assign(v1187,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v945,R.get(v1188,v1189),v1172)),", "),v1187),")"))
v1189 = R.assign(v1189,R.bin("-",v1189,R.num("1")))
end
do return v1187 end
end
if R.bin("==",v1173,"field") then
local v1190 = R.get(v1171,R.num("1"))
if (R.bin("==",R.get(v1190,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1172),R.num("5")) and R.call(v913,R.get(v1172,R.num("5")),R.get(v1190,R.num("1")))))) then
local v1191 = R.call(v934,R.get(v1190,R.num("1")),R.get(v1171,R.num("2")),v1172)
if R.bin("!=",v1191,"") then
do return v1191 end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",R.call(v945,R.get(v1171,R.num("1")),v1172)),", "),R.call(v935,R.get(v1171,R.num("2")))),")") end
end
if R.bin("==",v1173,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v945,R.get(v1171,R.num("1")),v1172)),", "),R.call(v945,R.get(v1171,R.num("2")),v1172)),")") end
end
if R.bin("==",v1173,"call") then
local v1192 = R.get(v1171,R.num("1"))
if R.bin("==",R.get(v1192,R.num("0")),"field") then
local v1193 = R.get(v1192,R.num("1"))
local v1194 = R.get(v1192,R.num("2"))
if (R.bin("==",R.get(v1193,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1172),R.num("5")) and R.call(v913,R.get(v1172,R.num("5")),R.get(v1193,R.num("1")))))) then
local v1195 = R.call(v934,R.get(v1193,R.num("1")),v1194,v1172)
if R.bin("!=",v1195,"") then
do return R.bin("+",R.bin("+",R.bin("+","R.call(",v1195),R.call(v944,R.get(v1171,R.num("2")),v1172)),")") end
end
end
local v1196 = R.bin("+","v_",R.call(v923,v1194))
if (R.bin(">",R.call(P["len"],v1172),R.num("5")) and R.call(v913,R.get(v1172,R.num("5")),v1194)) then
v1196 = R.assign(v1196,R.bin("+","v_",R.call(v923,v1194)))
else
local v1197 = R.call(v925,v1172,v1194)
if R.bin("!=",v1197,"") then
v1196 = R.assign(v1196,v1197)
else
local v1198 = R.call(v933,v1194,v1172)
if R.bin("!=",v1198,"") then
v1196 = R.assign(v1196,v1198)
elseif R.call(v916,v1194,v1172) then
v1196 = R.assign(v1196,R.bin("+","simp_",v1194))
elseif R.call(v914,v1194) then
v1196 = R.assign(v1196,R.call(v915,v1194))
end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.dot(",R.call(v945,v1193,v1172)),", "),R.call(v935,v1194)),", "),v1196),R.call(v944,R.get(v1171,R.num("2")),v1172)),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v945,v1192,v1172)),R.call(v944,R.get(v1171,R.num("2")),v1172)),")") end
end
if R.bin("==",v1173,"closure") then
do return R.call(v943,v1171,v1172) end
end
if R.bin("==",v1173,"maplit") then
local v1199 = R.get(v1171,R.num("1"))
local v1200 = R.get(v1171,R.num("2"))
local v1201 = R.get(v1171,R.num("3"))
local v1202 = R.list()
local v1203 = R.num("0")
while R.bin("<",v1203,R.call(P["len"],v1200)) do
R.call(P["push_back"],v1202,R.call(v945,R.get(v1200,v1203),v1172))
R.call(P["push_back"],v1202,R.call(v945,R.get(v1201,v1203),v1172))
v1203 = R.assign(v1203,R.bin("+",v1203,R.num("1")))
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.map(",R.call(v935,v1199)),",{"),R.call(P["join"],v1202,",")),"})") end
end
if R.bin("==",v1173,"ifexpr") then
do return R.call(v952,v1171,v1172) end
end
if R.bin("==",v1173,"matchexpr") then
do return R.call(v953,v1171,v1172) end
end
if R.bin("==",v1173,"loopexpr") then
do return R.call(v954,v1171,v1172) end
end
if R.bin("==",v1173,"unary") then
local v1204 = R.get(v1171,R.num("1"))
local v1205 = R.call(v945,R.get(v1171,R.num("2")),v1172)
if (R.bin("==",v1204,"not") or R.bin("==",v1204,"!")) then
do return R.bin("+",R.bin("+","(not ",v1205),")") end
end
if R.bin("==",v1204,"-") then
do return R.bin("+",R.bin("+","R.neg(",v1205),")") end
end
do return v1205 end
end
if R.bin("==",v1173,"binary") then
local v1206 = R.get(v1171,R.num("1"))
local v1207 = R.call(v945,R.get(v1171,R.num("2")),v1172)
local v1208 = R.call(v945,R.get(v1171,R.num("3")),v1172)
if (R.bin("==",v1206,"and") or R.bin("==",v1206,"&&")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1207)," and "),v1208),")") end
end
if (R.bin("==",v1206,"or") or R.bin("==",v1206,"||")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1207)," or "),v1208),")") end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.bin(",R.call(v935,v1206)),", "),v1207),", "),v1208),")") end
end
do return "R.None" end

end
return R.None
end end
error("no matching clause for cg_expr") end)
v911["cg_expr"] = v945
v946 = R.fn("cg_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1209 = R.patternArg(A,K,0,"lines")
local v1210 = R.patternArg(A,K,1,"stmts")
local v1211 = R.patternArg(A,K,2,"level")
local v1212 = R.patternArg(A,K,3,"ctx")

do
for v1213 in R.iter(v1210) do
if true then
local v1214 = v1213

R.call(v950,v1209,v1214,v1211,v1212)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_body") end)
v911["cg_body"] = v946
v947 = R.fn("cg_go_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1215 = R.patternArg(A,K,0,"lines")
local v1216 = R.patternArg(A,K,1,"node")
local v1217 = R.patternArg(A,K,2,"level")
local v1218 = R.patternArg(A,K,3,"ctx")

do
local v1219 = R.call(v941,v1217)
if R.bin("==",R.get(v1216,R.num("0")),"call") then
local v1220 = R.get(v1216,R.num("1"))
local v1221 = R.get(v1216,R.num("2"))
if R.bin("==",R.get(v1220,R.num("0")),"field") then
local v1222 = R.get(v1220,R.num("1"))
local v1223 = R.get(v1220,R.num("2"))
local v1224 = R.bin("+","v_",R.call(v923,v1223))
if (R.bin(">",R.call(P["len"],v1218),R.num("5")) and R.call(v913,R.get(v1218,R.num("5")),v1223)) then
v1224 = R.assign(v1224,R.bin("+","v_",R.call(v923,v1223)))
else
local v1225 = R.call(v925,v1218,v1223)
if R.bin("!=",v1225,"") then
v1224 = R.assign(v1224,v1225)
else
local v1226 = R.call(v933,v1223,v1218)
if R.bin("!=",v1226,"") then
v1224 = R.assign(v1224,v1226)
elseif R.call(v916,v1223,v1218) then
v1224 = R.assign(v1224,R.bin("+","simp_",v1223))
elseif R.call(v914,v1223) then
v1224 = R.assign(v1224,R.call(v915,v1223))
end
end
end
R.call(P["push_back"],v1215,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1219,"R.spawn(R.dot, "),R.call(v945,v1222,v1218)),", "),R.call(v935,v1223)),", "),v1224),R.call(v944,v1221,v1218)),")"))
else
R.call(P["push_back"],v1215,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1219,"R.spawn(R.call, "),R.call(v945,v1220,v1218)),R.call(v944,v1221,v1218)),")"))
end
else
R.call(P["push_back"],v1215,R.bin("+",R.bin("+",R.bin("+",v1219,"R.spawn(R.call, "),R.call(v945,v1216,v1218)),")"))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_go_stmt") end)
v911["cg_go_stmt"] = v947
v948 = R.fn("cg_select",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1227 = R.patternArg(A,K,0,"lines")
local v1228 = R.patternArg(A,K,1,"node")
local v1229 = R.patternArg(A,K,2,"level")
local v1230 = R.patternArg(A,K,3,"ctx")

do
local v1231 = R.call(v941,v1229)
local v1232 = R.call(v941,R.bin("+",v1229,R.num("1")))
local v1233 = R.get(v1228,R.num("1"))
R.call(P["push_back"],v1227,R.bin("+",v1231,"do"))
R.call(P["push_back"],v1227,R.bin("+",v1232,"local _cases = {}"))
local v1234 = R.num("1")
local v1235 = false
local v1236 = R.list()
for v1237 in R.iter(v1233) do
if true then
local v1238 = v1237

if R.bin("==",R.get(v1238,R.num("0")),"default") then
v1235 = R.assign(v1235,true)
v1236 = R.assign(v1236,R.get(v1238,R.num("1")))
else
if R.bin("==",R.get(v1238,R.num("0")),"recv") then
R.call(P["push_back"],v1227,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1232,"_cases["),R.call(R["str"],v1234)),"] = {\"recv\", "),R.call(v945,R.get(v1238,R.num("2")),v1230)),"}"))
else
R.call(P["push_back"],v1227,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1232,"_cases["),R.call(R["str"],v1234)),"] = {\"send\", "),R.call(v945,R.get(v1238,R.num("1")),v1230)),", "),R.call(v945,R.get(v1238,R.num("2")),v1230)),"}"))
end
v1234 = R.assign(v1234,R.bin("+",v1234,R.num("1")))
end
end end
local v1239 = "false"
if v1235 then
v1239 = R.assign(v1239,"true")
end
R.call(P["push_back"],v1227,R.bin("+",R.bin("+",R.bin("+",v1232,"local _idx, _val = R.select(_cases, "),v1239),")"))
local v1240 = true
local v1241 = R.num("1")
for v1242 in R.iter(v1233) do
if true then
local v1243 = v1242

if R.bin("!=",R.get(v1243,R.num("0")),"default") then
if v1240 then
R.call(P["push_back"],v1227,R.bin("+",R.bin("+",R.bin("+",v1232,"if _idx == "),R.call(R["str"],v1241))," then"))
v1240 = R.assign(v1240,false)
else
R.call(P["push_back"],v1227,R.bin("+",R.bin("+",R.bin("+",v1232,"elseif _idx == "),R.call(R["str"],v1241))," then"))
end
if (R.bin("==",R.get(v1243,R.num("0")),"recv") and R.bin("!=",R.get(v1243,R.num("1")),"")) then
R.call(P["push_back"],v1227,R.bin("+",R.bin("+",R.bin("+",R.call(v941,R.bin("+",v1229,R.num("2"))),"local v_"),R.call(v923,R.get(v1243,R.num("1"))))," = (function(v) if v==nil then return R.None end return v end)(_val)"))
end
R.call(v946,v1227,R.get(v1243,R.num("3")),R.bin("+",v1229,R.num("2")),v1230)
v1241 = R.assign(v1241,R.bin("+",v1241,R.num("1")))
end
end end
if v1235 then
if v1240 then
R.call(v946,v1227,v1236,R.bin("+",v1229,R.num("1")),v1230)
else
R.call(P["push_back"],v1227,R.bin("+",v1232,"else"))
R.call(v946,v1227,v1236,R.bin("+",v1229,R.num("2")),v1230)
end
end
if (not v1240) then
R.call(P["push_back"],v1227,R.bin("+",v1232,"end"))
end
R.call(P["push_back"],v1227,R.bin("+",v1231,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_select") end)
v911["cg_select"] = v948
v949 = R.fn("cg_target_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1244 = R.patternArg(A,K,0,"node")
local v1245 = R.patternArg(A,K,1,"ctx")

do
local v1246 = R.get(v1244,R.num("0"))
if R.bin("==",v1246,"var") then
do return R.call(v945,v1244,v1245) end
end
if R.bin("==",v1246,"field") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v949,R.get(v1244,R.num("1")),v1245)),", R.atom("),R.call(v935,R.get(v1244,R.num("2")))),"))") end
end
if R.bin("==",v1246,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v949,R.get(v1244,R.num("1")),v1245)),", "),R.call(v945,R.get(v1244,R.num("2")),v1245)),")") end
end
R.call(v293["fail"],"unsupported assignment target")
do return "nil" end

end
return R.None
end end
error("no matching clause for cg_target_get") end)
v911["cg_target_get"] = v949
v950 = R.fn("cg_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1247 = R.patternArg(A,K,0,"lines")
local v1248 = R.patternArg(A,K,1,"node")
local v1249 = R.patternArg(A,K,2,"level")
local v1250 = R.patternArg(A,K,3,"ctx")

do
local v1251 = R.call(v941,v1249)
local v1252 = R.get(v1248,R.num("0"))
if R.bin("==",v1252,"decl") then
if R.bin("==",v1249,R.num("0")) then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1251,"v_"),R.call(v923,R.get(v1248,R.num("1"))))," = "),R.call(v945,R.get(v1248,R.num("2")),v1250)))
else
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1251,"local v_"),R.call(v923,R.get(v1248,R.num("1"))))," = "),R.call(v945,R.get(v1248,R.num("2")),v1250)))
end
elseif R.bin("==",v1252,"decl_typed") then
local v1253 = R.call(v777["type_encode"],R.get(v1248,R.num("2")),R.call(v922,v1250,R.num("9")),R.call(v922,v1250,R.num("7")))
local v1254 = R.call(v777["type_display"],R.get(v1248,R.num("2")),R.call(v922,v1250,R.num("9")),R.call(v922,v1250,R.num("7")))
local v1255 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",R.call(v945,R.get(v1248,R.num("3")),v1250)),","),R.call(v935,v1253)),",nil,"),R.call(v935,v1254)),")")
if R.bin("==",v1249,R.num("0")) then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1251,"v_"),R.call(v923,R.get(v1248,R.num("1"))))," = "),v1255))
else
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1251,"local v_"),R.call(v923,R.get(v1248,R.num("1"))))," = "),v1255))
end
elseif R.bin("==",v1252,"destructure") then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",v1251,"local _destructure = "),R.call(v945,R.get(v1248,R.num("2")),v1250)))
local v1256 = R.list()
local v1257 = R.call(v958,R.get(v1248,R.num("1")),"_destructure",v1256,v1250)
if R.bin("!=",R.get(v1257,R.num("0")),"true") then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1251,"if not ("),R.get(v1257,R.num("0"))),") then error("),R.call(v935,"pattern match failed")),") end"))
end
for v1258 in R.iter(R.get(v1257,R.num("1"))) do
if true then
local v1259 = v1258

R.call(P["push_back"],v1247,R.bin("+",v1251,v1259))
end end
elseif R.bin("==",v1252,"labeled") then
R.call(P["push_back"],v1247,R.bin("+",v1251,"do"))
R.call(P["push_back"],v1247,R.bin("+",v1251,"    local unused = (function()"))
local v1260 = R.call(v931,v1250,R.get(v1248,R.num("1")))
R.call(v946,v1247,R.get(v1248,R.num("2")),R.bin("+",v1249,R.num("2")),v1260)
R.call(P["push_back"],v1247,R.bin("+",v1251,"    end)()"))
R.call(P["push_back"],v1247,R.bin("+",v1251,"end"))
elseif R.bin("==",v1252,"break_label") then
if R.call(v932,v1250,R.get(v1248,R.num("1"))) then
R.call(P["push_back"],v1247,R.bin("+",v1251,"do return end"))
else
R.call(v293["fail"],R.bin("+","unknown break label ",R.get(v1248,R.num("1"))))
end
elseif R.bin("==",v1252,"assign") then
local v1261 = R.get(v1248,R.num("1"))
if R.bin("==",R.get(v1261,R.num("0")),"var") then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1251,"v_"),R.call(v923,R.get(v1261,R.num("1"))))," = "),R.call(v945,R.get(v1248,R.num("2")),v1250)))
elseif R.bin("==",R.get(v1261,R.num("0")),"index") then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1251,"R.set("),R.call(v949,R.get(v1261,R.num("1")),v1250)),", "),R.call(v945,R.get(v1261,R.num("2")),v1250)),", "),R.call(v945,R.get(v1248,R.num("2")),v1250)),")"))
elseif R.bin("==",R.get(v1261,R.num("0")),"field") then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1251,"R.set("),R.call(v949,R.get(v1261,R.num("1")),v1250)),", R.atom("),R.call(v935,R.get(v1261,R.num("2")))),"), "),R.call(v945,R.get(v1248,R.num("2")),v1250)),")"))
else
R.call(v293["fail"],"unsupported assignment target")
end
elseif R.bin("==",v1252,"expr") then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",v1251,"do local unused = "),R.call(v945,R.get(v1248,R.num("1")),v1250))," end"))
elseif R.bin("==",v1252,"return") then
local v1262 = R.call(v945,R.get(v1248,R.num("1")),v1250)
if R.bin(">",R.call(P["len"],R.call(v922,v1250,R.num("8"))),R.num("0")) then
local v1263 = R.call(v777["type_encode"],R.get(v1250,R.num("8")),R.call(v922,v1250,R.num("9")),R.call(v922,v1250,R.num("7")))
local v1264 = R.call(v777["type_display"],R.get(v1250,R.num("8")),R.call(v922,v1250,R.num("9")),R.call(v922,v1250,R.num("7")))
v1262 = R.assign(v1262,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",v1262),","),R.call(v935,v1263)),",G,"),R.call(v935,v1264)),")"))
end
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",v1251,"do return "),v1262)," end"))
elseif R.bin("==",v1252,"break") then
R.call(P["push_back"],v1247,R.bin("+",v1251,"do break end"))
elseif R.bin("==",v1252,"break_value") then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",v1251,"do _result = "),R.call(v945,R.get(v1248,R.num("1")),v1250)),"; break end"))
elseif R.bin("==",v1252,"send") then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1251,"R.send("),R.call(v945,R.get(v1248,R.num("1")),v1250)),", "),R.call(v945,R.get(v1248,R.num("2")),v1250)),")"))
elseif R.bin("==",v1252,"go") then
R.call(v947,v1247,R.get(v1248,R.num("1")),v1249,v1250)
elseif R.bin("==",v1252,"yield") then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",v1251,"emitValue("),R.call(v945,R.get(v1248,R.num("1")),v1250)),")"))
elseif R.bin("==",v1252,"select") then
R.call(v948,v1247,v1248,v1249,v1250)
elseif R.bin("==",v1252,"if") then
local v1265 = R.get(v1248,R.num("1"))
local v1266 = R.get(v1248,R.num("2"))
local v1267 = true
for v1268 in R.iter(v1265) do
if true then
local v1269 = v1268

if v1267 then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",v1251,"if "),R.call(v945,R.get(v1269,R.num("0")),v1250))," then"))
v1267 = R.assign(v1267,false)
else
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",v1251,"elseif "),R.call(v945,R.get(v1269,R.num("0")),v1250))," then"))
end
R.call(v946,v1247,R.get(v1269,R.num("1")),R.bin("+",v1249,R.num("1")),v1250)
end end
if R.bin(">",R.call(P["len"],v1266),R.num("0")) then
R.call(P["push_back"],v1247,R.bin("+",v1251,"else"))
R.call(v946,v1247,v1266,R.bin("+",v1249,R.num("1")),v1250)
end
R.call(P["push_back"],v1247,R.bin("+",v1251,"end"))
elseif R.bin("==",v1252,"while") then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",v1251,"while "),R.call(v945,R.get(v1248,R.num("1")),v1250))," do"))
R.call(v946,v1247,R.get(v1248,R.num("2")),R.bin("+",v1249,R.num("1")),v1250)
R.call(P["push_back"],v1247,R.bin("+",v1251,"end"))
elseif R.bin("==",v1252,"for") then
local v1270 = R.call(v945,R.get(v1248,R.num("2")),v1250)
if (R.bin(">",R.call(P["len"],v1248),R.num("4")) and R.get(v1248,R.num("4"))) then
v1270 = R.assign(v1270,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1270),")"))
end
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",v1251,"for _item in R.iter("),v1270),") do"))
local v1271 = R.list()
local v1272 = R.call(v958,R.get(v1248,R.num("1")),"_item",v1271,v1250)
if R.bin("!=",R.get(v1272,R.num("0")),"true") then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",v1251,"    if "),R.get(v1272,R.num("0")))," then"))
for v1273 in R.iter(R.get(v1272,R.num("1"))) do
if true then
local v1274 = v1273

R.call(P["push_back"],v1247,R.bin("+",R.bin("+",v1251,"        "),v1274))
end end
R.call(v946,v1247,R.get(v1248,R.num("3")),R.bin("+",v1249,R.num("2")),v1250)
R.call(P["push_back"],v1247,R.bin("+",v1251,"    end"))
else
for v1275 in R.iter(R.get(v1272,R.num("1"))) do
if true then
local v1276 = v1275

R.call(P["push_back"],v1247,R.bin("+",R.bin("+",v1251,"    "),v1276))
end end
R.call(v946,v1247,R.get(v1248,R.num("3")),R.bin("+",v1249,R.num("1")),v1250)
end
R.call(P["push_back"],v1247,R.bin("+",v1251,"end"))
elseif (R.bin("==",v1252,"fun") or R.bin("==",v1252,"op")) then
if R.bin("==",R.get(v1248,R.num("0")),"fun") then
local v1277 = R.bin("+","v_",R.call(v923,R.get(v1248,R.num("1"))))
R.call(v917,R.get(v1250,R.num("5")),R.get(v1248,R.num("1")))
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",v1251,"local "),v1277))
R.call(v966,v1247,v1248,v1277,v1250)
end
elseif R.bin("==",v1252,"mod") then
local v1278 = R.call(v927,v1250,R.get(v1248,R.num("1")))
if R.bin("==",v1278,"") then
v1278 = R.assign(v1278,R.call(v929,v1250,"mod"))
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",v1251,"local "),v1278))
end
R.call(v926,v1250,R.get(v1248,R.num("1")),v1278)
R.call(P["push_back"],v1247,R.bin("+",v1251,"do"))
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",v1251,"    "),v1278)," = {__module=true}"))
local v1279 = R.list()
R.call(v920,R.get(v1248,R.num("2")),v1279)
local v1280 = R.call(v930,v1250,v1279)
R.set(v1280,R.num("12"),R.list())
R.call(v965,v1247,v1278,R.get(v1248,R.num("2")),R.bin("+",v1249,R.num("1")),v1280)
R.call(P["push_back"],v1247,R.bin("+",v1251,"end"))
elseif R.bin("==",v1252,"use") then
R.call(v964,R.get(v1248,R.num("1")),v1250)
elseif R.bin("==",v1252,"use_legacy") then
do return R["None"] end
elseif R.bin("==",v1252,"typedef") then
do return R["None"] end
else
R.call(v293["fail"],R.bin("+","unsupported statement ",v1252))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_stmt") end)
v911["cg_stmt"] = v950
v951 = R.fn("cg_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1281 = R.patternArg(A,K,0,"lines")
local v1282 = R.patternArg(A,K,1,"stmts")
local v1283 = R.patternArg(A,K,2,"level")
local v1284 = R.patternArg(A,K,3,"ctx")

do
local v1285 = R.num("0")
while R.bin("<",v1285,R.call(P["len"],v1282)) do
if (R.bin("==",v1285,R.bin("-",R.call(P["len"],v1282),R.num("1"))) and R.bin("==",R.get(R.get(v1282,v1285),R.num("0")),"expr")) then
R.call(P["push_back"],v1281,R.bin("+",R.bin("+",R.bin("+",R.call(v941,v1283),"do return "),R.call(v945,R.get(R.get(v1282,v1285),R.num("1")),v1284))," end"))
else
R.call(v950,v1281,R.get(v1282,v1285),v1283,v1284)
end
v1285 = R.assign(v1285,R.bin("+",v1285,R.num("1")))
end
R.call(P["push_back"],v1281,R.bin("+",R.call(v941,v1283),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_branch_body") end)
v911["cg_branch_body"] = v951
v952 = R.fn("cg_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1286 = R.patternArg(A,K,0,"node")
local v1287 = R.patternArg(A,K,1,"ctx")

do
local v1288 = R.list("(function()")
local v1289 = R.get(v1286,R.num("1"))
local v1290 = R.get(v1286,R.num("2"))
local v1291 = true
for v1292 in R.iter(v1289) do
if true then
local v1293 = v1292

if v1291 then
R.call(P["push_back"],v1288,R.bin("+",R.bin("+","    if ",R.call(v945,R.get(v1293,R.num("0")),v1287))," then"))
v1291 = R.assign(v1291,false)
else
R.call(P["push_back"],v1288,R.bin("+",R.bin("+","    elseif ",R.call(v945,R.get(v1293,R.num("0")),v1287))," then"))
end
R.call(v951,v1288,R.get(v1293,R.num("1")),R.num("2"),v1287)
end end
if R.bin(">",R.call(P["len"],v1290),R.num("0")) then
R.call(P["push_back"],v1288,"    else")
R.call(v951,v1288,v1290,R.num("2"),v1287)
end
R.call(P["push_back"],v1288,"    end")
R.call(P["push_back"],v1288,"    do return R.None end")
R.call(P["push_back"],v1288,"end)()")
do return R.call(P["join"],v1288,"\n") end

end
return R.None
end end
error("no matching clause for cg_if_expr") end)
v911["cg_if_expr"] = v952
v953 = R.fn("cg_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1294 = R.patternArg(A,K,0,"node")
local v1295 = R.patternArg(A,K,1,"ctx")

do
local v1296 = R.list("(function()")
local v1297 = R.get(v1294,R.num("1"))
local v1298 = R.call(v945,R.get(v1297,R.num("0")),v1295)
if R.bin(">",R.call(P["len"],v1297),R.num("1")) then
local v1299 = R.list()
for v1300 in R.iter(v1297) do
if true then
local v1301 = v1300

R.call(P["push_back"],v1299,R.call(v945,v1301,v1295))
end end
v1298 = R.assign(v1298,R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1299,", ")),")"))
end
R.call(P["push_back"],v1296,R.bin("+","    local _match_val = ",v1298))
for v1302 in R.iter(R.get(v1294,R.num("2"))) do
if true then
local v1303 = v1302

local v1304 = R.get(v1303,R.num("0"))
local v1305 = R.get(v1303,R.num("1"))
local v1306 = R.get(v1303,R.num("2"))
local v1307 = R.list()
local v1308 = R.call(v958,v1304,"_match_val",v1307,v1295)
local v1309 = R.get(v1308,R.num("0"))
local v1310 = R.get(v1308,R.num("1"))
R.call(P["push_back"],v1296,R.bin("+",R.bin("+","    if ",v1309)," then"))
for v1311 in R.iter(v1310) do
if true then
local v1312 = v1311

R.call(P["push_back"],v1296,R.bin("+","        ",v1312))
end end
if R.bin(">",R.call(P["len"],v1305),R.num("0")) then
R.call(P["push_back"],v1296,R.bin("+",R.bin("+","        if ",R.call(v945,R.get(v1305,R.num("0")),v1295))," then"))
R.call(v951,v1296,v1306,R.num("3"),v1295)
R.call(P["push_back"],v1296,"        end")
else
R.call(v951,v1296,v1306,R.num("2"),v1295)
end
R.call(P["push_back"],v1296,"    end")
end end
R.call(P["push_back"],v1296,"    do return R.None end")
R.call(P["push_back"],v1296,"end)()")
do return R.call(P["join"],v1296,"\n") end

end
return R.None
end end
error("no matching clause for cg_match_expr") end)
v911["cg_match_expr"] = v953
v954 = R.fn("cg_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1313 = R.patternArg(A,K,0,"node")
local v1314 = R.patternArg(A,K,1,"ctx")

do
local v1315 = R.list("(function()","    local _result = R.None")
local v1316 = R.get(v1313,R.num("1"))
local v1317 = R.get(v1313,R.num("2"))
local v1318 = R.get(v1313,R.num("3"))
local v1319 = R.get(v1313,R.num("4"))
local v1320 = R.get(v1313,R.num("5"))
if R.bin("==",v1316,"while") then
R.call(P["push_back"],v1315,R.bin("+",R.bin("+","    while ",R.call(v945,v1317,v1314))," do"))
R.call(v946,v1315,v1320,R.num("2"),v1314)
R.call(P["push_back"],v1315,"    end")
elseif R.bin("==",v1316,"loop") then
R.call(P["push_back"],v1315,"    while true do")
R.call(v946,v1315,v1320,R.num("2"),v1314)
R.call(P["push_back"],v1315,"    end")
else
local v1321 = R.call(v945,v1319,v1314)
if R.bin("==",v1316,"efor") then
v1321 = R.assign(v1321,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1321),")"))
end
R.call(P["push_back"],v1315,R.bin("+",R.bin("+","    for _item in R.iter(",v1321),") do"))
local v1322 = R.list()
local v1323 = R.call(v958,v1318,"_item",v1322,v1314)
local v1324 = R.get(v1323,R.num("0"))
local v1325 = R.get(v1323,R.num("1"))
if R.bin("!=",v1324,"true") then
R.call(P["push_back"],v1315,R.bin("+",R.bin("+","        if ",v1324)," then"))
for v1326 in R.iter(v1325) do
if true then
local v1327 = v1326

R.call(P["push_back"],v1315,R.bin("+","            ",v1327))
end end
R.call(v946,v1315,v1320,R.num("3"),v1314)
R.call(P["push_back"],v1315,"        end")
else
for v1328 in R.iter(v1325) do
if true then
local v1329 = v1328

R.call(P["push_back"],v1315,R.bin("+","        ",v1329))
end end
R.call(v946,v1315,v1320,R.num("2"),v1314)
end
R.call(P["push_back"],v1315,"    end")
end
R.call(P["push_back"],v1315,"    do return _result end")
R.call(P["push_back"],v1315,"end)()")
do return R.call(P["join"],v1315,"\n") end

end
return R.None
end end
error("no matching clause for cg_loop_expr") end)
v911["cg_loop_expr"] = v954
v955 = R.fn("seen_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"seen","name"},false,false) then
local v1330 = R.patternArg(A,K,0,"seen")
local v1331 = R.patternArg(A,K,1,"name")

do
for v1332 in R.iter(v1330) do
if true then
local v1333 = v1332

if R.bin("==",R.get(v1333,R.num("0")),v1331) then
do return R.get(v1333,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for seen_find") end)
v911["seen_find"] = v955
v956 = R.fn("unwrap_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1334 = R.patternArg(A,K,0,"pat")

do
if R.bin("==",R.get(v1334,R.num("0")),"pann") then
do return R.call(v956,R.get(v1334,R.num("1"))) end
end
do return v1334 end

end
return R.None
end end
error("no matching clause for unwrap_pattern") end)
v911["unwrap_pattern"] = v956
v957 = R.fn("pat_arg_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1335 = R.patternArg(A,K,0,"pat")

do
local v1336 = R.call(v956,v1335)
if R.bin("==",R.get(v1336,R.num("0")),"pvar") then
do return R.call(v935,R.get(v1336,R.num("1"))) end
end
do return "false" end

end
return R.None
end end
error("no matching clause for pat_arg_name") end)
v911["pat_arg_name"] = v957
v958 = R.fn("pat_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","val","seen","ctx"},false,false) then
local v1337 = R.patternArg(A,K,0,"pat")
local v1338 = R.patternArg(A,K,1,"val")
local v1339 = R.patternArg(A,K,2,"seen")
local v1340 = R.patternArg(A,K,3,"ctx")

do
local v1341 = R.get(v1337,R.num("0"))
if R.bin("==",v1341,"pann") then
local v1342 = R.call(v777["type_encode"],R.get(v1337,R.num("2")),R.call(v922,v1340,R.num("9")),R.call(v922,v1340,R.num("7")))
local v1343 = R.call(v958,R.get(v1337,R.num("1")),v1338,v1339,v1340)
local v1344 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternTyped(",v1338),", "),R.call(v935,v1342)),", G)")
if R.bin("!=",R.get(v1343,R.num("0")),"true") then
v1344 = R.assign(v1344,R.bin("+",R.bin("+",v1344," and "),R.get(v1343,R.num("0"))))
end
do return R.list(v1344,R.get(v1343,R.num("1"))) end
end
if R.bin("==",v1341,"pwild") then
do return R.list("true",R.list()) end
end
if R.bin("==",v1341,"pvar") then
local v1345 = R.get(v1337,R.num("1"))
local v1346 = R.call(v955,v1339,v1345)
if R.bin("!=",v1346,"") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1338),", "),v1346),")"),R.list()) end
end
R.call(P["push_back"],v1339,R.list(v1345,v1338))
do return R.list("true",R.list(R.bin("+",R.bin("+",R.bin("+","local v_",R.call(v923,v1345))," = "),v1338))) end
end
if R.bin("==",v1341,"plit") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1338),", "),R.call(v945,R.get(v1337,R.num("1")),v1340)),")"),R.list()) end
end
if R.bin("==",v1341,"pprefix") then
local v1347 = R.call(v945,R.get(v1337,R.num("1")),v1340)
local v1348 = R.call(v958,R.get(v1337,R.num("2")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternAfter(",v1338),", "),v1347),")"),v1339,v1340)
local v1349 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternPrefix(",v1338),", "),v1347),")")
if R.bin("!=",R.get(v1348,R.num("0")),"true") then
v1349 = R.assign(v1349,R.bin("+",R.bin("+",v1349," and "),R.get(v1348,R.num("0"))))
end
do return R.list(v1349,R.get(v1348,R.num("1"))) end
end
if R.bin("==",v1341,"plist") then
local v1350 = R.get(v1337,R.num("1"))
local v1351 = R.get(v1337,R.num("2"))
local v1352 = R.list()
local v1353 = R.list()
if R.bin(">",R.call(P["len"],v1351),R.num("0")) then
R.call(P["push_back"],v1352,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternList(",v1338),", "),R.call(R["str"],R.call(P["len"],v1350))),")"))
else
R.call(P["push_back"],v1352,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1338),", "),R.call(v935,"List")),", "),R.call(R["str"],R.call(P["len"],v1350))),")"))
end
R.call(P["push_back"],v1352,R.bin("+",R.bin("+","R.patternShape(",v1338),", false)"))
local v1354 = R.num("0")
for v1355 in R.iter(v1350) do
if true then
local v1356 = v1355

local v1357 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1338),", "),R.call(R["str"],v1354)),")")
local v1358 = R.call(v958,v1356,v1357,v1339,v1340)
if R.bin("!=",R.get(v1358,R.num("0")),"true") then
R.call(P["push_back"],v1352,R.get(v1358,R.num("0")))
end
for v1359 in R.iter(R.get(v1358,R.num("1"))) do
if true then
local v1360 = v1359

R.call(P["push_back"],v1353,v1360)
end end
v1354 = R.assign(v1354,R.bin("+",v1354,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1351),R.num("0")) then
local v1361 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternRest(",v1338),", "),R.call(R["str"],R.call(P["len"],v1350))),")")
local v1362 = R.call(v958,R.get(v1351,R.num("0")),v1361,v1339,v1340)
if R.bin("!=",R.get(v1362,R.num("0")),"true") then
R.call(P["push_back"],v1352,R.get(v1362,R.num("0")))
end
for v1363 in R.iter(R.get(v1362,R.num("1"))) do
if true then
local v1364 = v1363

R.call(P["push_back"],v1353,v1364)
end end
end
do return R.list(R.call(P["join"],v1352," and "),v1353) end
end
if (R.bin("==",v1341,"ptag") or R.bin("==",v1341,"ptuple")) then
local v1365 = "Tuple"
local v1366 = false
if R.bin("==",v1341,"ptag") then
v1365 = R.assign(v1365,R.get(v1337,R.num("1")))
v1366 = R.assign(v1366,true)
end
local v1367 = R.get(v1337,R.num("1"))
if R.bin("==",v1341,"ptag") then
v1367 = R.assign(v1367,R.get(v1337,R.num("2")))
end
local v1368 = R.list()
local v1369 = R.list()
R.call(P["push_back"],v1368,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1338),", "),R.call(v935,v1365)),", "),R.call(R["str"],R.call(P["len"],v1367))),")"))
if v1366 then
R.call(P["push_back"],v1368,R.bin("+",R.bin("+","R.patternShape(",v1338),", true)"))
else
R.call(P["push_back"],v1368,R.bin("+",R.bin("+","R.patternShape(",v1338),", false)"))
end
local v1370 = R.num("0")
for v1371 in R.iter(v1367) do
if true then
local v1372 = v1371

local v1373 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1338),", "),R.call(R["str"],v1370)),")")
local v1374 = R.call(v958,v1372,v1373,v1339,v1340)
if R.bin("!=",R.get(v1374,R.num("0")),"true") then
R.call(P["push_back"],v1368,R.get(v1374,R.num("0")))
end
for v1375 in R.iter(R.get(v1374,R.num("1"))) do
if true then
local v1376 = v1375

R.call(P["push_back"],v1369,v1376)
end end
v1370 = R.assign(v1370,R.bin("+",v1370,R.num("1")))
end end
do return R.list(R.call(P["join"],v1368," and "),v1369) end
end
if R.bin("==",v1341,"pmap") then
local v1377 = R.get(v1337,R.num("1"))
local v1378 = R.get(v1337,R.num("2"))
local v1379 = R.get(v1337,R.num("3"))
local v1380 = R.list()
local v1381 = R.list()
R.call(P["push_back"],v1380,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternMap(",v1338),", "),R.call(v935,v1377)),")"))
local v1382 = R.num("0")
while R.bin("<",v1382,R.call(P["len"],v1378)) do
local v1383 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1338),", "),R.call(v945,R.get(v1378,v1382),v1340)),")")
R.call(P["push_back"],v1380,R.bin("+",v1383," ~= nil"))
local v1384 = R.call(v958,R.get(v1379,v1382),v1383,v1339,v1340)
if R.bin("!=",R.get(v1384,R.num("0")),"true") then
R.call(P["push_back"],v1380,R.get(v1384,R.num("0")))
end
for v1385 in R.iter(R.get(v1384,R.num("1"))) do
if true then
local v1386 = v1385

R.call(P["push_back"],v1381,v1386)
end end
v1382 = R.assign(v1382,R.bin("+",v1382,R.num("1")))
end
do return R.list(R.call(P["join"],v1380," and "),v1381) end
end
do return R.list("true",R.list()) end

end
return R.None
end end
error("no matching clause for pat_code") end)
v911["pat_code"] = v958
v959 = R.fn("stmts_have_yield",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1387 = R.patternArg(A,K,0,"stmts")

do
for v1388 in R.iter(v1387) do
if true then
local v1389 = v1388

local v1390 = R.get(v1389,R.num("0"))
if R.bin("==",v1390,"yield") then
do return true end
end
if R.bin("==",v1390,"if") then
for v1391 in R.iter(R.get(v1389,R.num("1"))) do
if true then
local v1392 = v1391

if R.call(v959,R.get(v1392,R.num("1"))) then
do return true end
end
end end
if R.call(v959,R.get(v1389,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1390,"while") then
if R.call(v959,R.get(v1389,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1390,"for") then
if R.call(v959,R.get(v1389,R.num("3"))) then
do return true end
end
elseif R.bin("==",v1390,"labeled") then
if R.call(v959,R.get(v1389,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1390,"select") then
for v1393 in R.iter(R.get(v1389,R.num("1"))) do
if true then
local v1394 = v1393

if (R.bin("==",R.get(v1394,R.num("0")),"recv") or R.bin("==",R.get(v1394,R.num("0")),"send")) then
if R.call(v959,R.get(v1394,R.num("3"))) then
do return true end
end
elseif R.call(v959,R.get(v1394,R.num("1"))) then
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
v911["stmts_have_yield"] = v959
v960 = R.fn("cg_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","clause","level","ctx"},false,false) then
local v1395 = R.patternArg(A,K,0,"lines")
local v1396 = R.patternArg(A,K,1,"clause")
local v1397 = R.patternArg(A,K,2,"level")
local v1398 = R.patternArg(A,K,3,"ctx")

do
local v1399 = R.get(v1396,R.num("0"))
local v1400 = R.get(v1396,R.num("2"))
local v1401 = R.get(v1396,R.num("3"))
local v1402 = R.list()
local v1403 = R.list()
if R.bin(">",R.call(P["len"],v1396),R.num("6")) then
v1402 = R.assign(v1402,R.get(v1396,R.num("6")))
end
if R.bin(">",R.call(P["len"],v1396),R.num("7")) then
v1403 = R.assign(v1403,R.get(v1396,R.num("7")))
end
local v1404 = R.list()
for v1405 in R.iter(v1399) do
if true then
local v1406 = v1405

R.call(P["push_back"],v1404,R.call(v957,v1406))
end end
local v1407 = R.bin("+",R.bin("+","{",R.call(P["join"],v1404,", ")),"}")
local v1408 = R.list()
local v1409 = R.list()
local v1410 = R.list()
local v1411 = "false"
if R.bin(">",R.call(P["len"],v1402),R.num("0")) then
v1411 = R.assign(v1411,"true")
end
local v1412 = "false"
if R.bin(">",R.call(P["len"],v1403),R.num("0")) then
v1412 = R.assign(v1412,"true")
end
R.call(P["push_back"],v1408,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1407),","),v1411),","),v1412),")"))
local v1413 = R.num("0")
for v1414 in R.iter(v1399) do
if true then
local v1415 = v1414

local v1416 = R.call(v957,v1415)
local v1417 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1413)),", "),v1416),")")
local v1418 = R.call(v958,v1415,v1417,v1410,v1398)
if R.bin("!=",R.get(v1418,R.num("0")),"true") then
R.call(P["push_back"],v1408,R.get(v1418,R.num("0")))
end
for v1419 in R.iter(R.get(v1418,R.num("1"))) do
if true then
local v1420 = v1419

R.call(P["push_back"],v1409,v1420)
end end
v1413 = R.assign(v1413,R.bin("+",v1413,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1402),R.num("0")) then
local v1421 = R.call(v958,v1402,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1399))),")"),v1410,v1398)
if R.bin("!=",R.get(v1421,R.num("0")),"true") then
R.call(P["push_back"],v1408,R.get(v1421,R.num("0")))
end
for v1422 in R.iter(R.get(v1421,R.num("1"))) do
if true then
local v1423 = v1422

R.call(P["push_back"],v1409,v1423)
end end
end
if R.bin(">",R.call(P["len"],v1403),R.num("0")) then
local v1424 = R.call(v958,v1403,R.bin("+",R.bin("+","R.patternKeys(K,",v1407),")"),v1410,v1398)
if R.bin("!=",R.get(v1424,R.num("0")),"true") then
R.call(P["push_back"],v1408,R.get(v1424,R.num("0")))
end
for v1425 in R.iter(R.get(v1424,R.num("1"))) do
if true then
local v1426 = v1425

R.call(P["push_back"],v1409,v1426)
end end
end
local v1427 = R.call(v941,v1397)
local v1428 = R.call(v941,R.bin("+",v1397,R.num("1")))
local v1429 = R.call(v941,R.bin("+",v1397,R.num("2")))
R.call(P["push_back"],v1395,R.bin("+",v1427,"do"))
R.call(P["push_back"],v1395,R.bin("+",v1428,"local G={}"))
R.call(P["push_back"],v1395,R.bin("+",R.bin("+",R.bin("+",v1428,"if "),R.call(P["join"],v1408," and "))," then"))
for v1430 in R.iter(v1409) do
if true then
local v1431 = v1430

R.call(P["push_back"],v1395,R.bin("+",v1429,v1431))
end end
if R.call(v959,v1401) then
if R.bin(">",R.call(P["len"],v1400),R.num("0")) then
R.call(P["push_back"],v1395,R.bin("+",R.bin("+",R.bin("+",v1429,"if "),R.call(v945,R.get(v1400,R.num("0")),v1398))," then"))
R.call(P["push_back"],v1395,R.bin("+",R.call(v941,R.bin("+",v1397,R.num("3"))),"return R.generator(function(emitValue)"))
R.call(v946,v1395,v1401,R.bin("+",v1397,R.num("4")),v1398)
R.call(P["push_back"],v1395,R.bin("+",R.call(v941,R.bin("+",v1397,R.num("3"))),"end)"))
R.call(P["push_back"],v1395,R.bin("+",v1429,"end"))
R.call(P["push_back"],v1395,R.bin("+",v1429,"do return R.None end"))
else
R.call(P["push_back"],v1395,R.bin("+",v1429,"return R.generator(function(emitValue)"))
R.call(v946,v1395,v1401,R.bin("+",v1397,R.num("3")),v1398)
R.call(P["push_back"],v1395,R.bin("+",v1429,"end)"))
end
elseif R.bin(">",R.call(P["len"],v1400),R.num("0")) then
R.call(P["push_back"],v1395,R.bin("+",R.bin("+",R.bin("+",v1429,"if "),R.call(v945,R.get(v1400,R.num("0")),v1398))," then"))
R.call(v946,v1395,v1401,R.bin("+",v1397,R.num("3")),v1398)
R.call(P["push_back"],v1395,R.bin("+",R.call(v941,R.bin("+",v1397,R.num("3"))),"do return R.None end"))
R.call(P["push_back"],v1395,R.bin("+",v1429,"end"))
else
R.call(v946,v1395,v1401,R.bin("+",v1397,R.num("2")),v1398)
R.call(P["push_back"],v1395,R.bin("+",v1429,"do return R.None end"))
end
R.call(P["push_back"],v1395,R.bin("+",v1428,"end"))
R.call(P["push_back"],v1395,R.bin("+",v1427,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_clause") end)
v911["cg_clause"] = v960
v961 = R.fn("cg_wrappers",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","name","clause","level","ctx"},false,false) then
local v1432 = R.patternArg(A,K,0,"lines")
local v1433 = R.patternArg(A,K,1,"name")
local v1434 = R.patternArg(A,K,2,"clause")
local v1435 = R.patternArg(A,K,3,"level")
local v1436 = R.patternArg(A,K,4,"ctx")

do
local v1437 = R.get(v1434,R.num("0"))
local v1438 = R.get(v1434,R.num("1"))
local v1439 = R.call(P["len"],v1437)
local v1440 = R.neg(R.num("1"))
local v1441 = R.num("0")
while R.bin("<",v1441,v1439) do
if (R.bin(">",R.call(P["len"],R.get(v1438,v1441)),R.num("0")) and R.bin("<",v1440,R.num("0"))) then
v1440 = R.assign(v1440,v1441)
end
v1441 = R.assign(v1441,R.bin("+",v1441,R.num("1")))
end
if R.bin("<",v1440,R.num("0")) then
do return R["None"] end
end
local v1442 = v1440
while R.bin("<",v1442,v1439) do
local v1443 = R.list()
local v1444 = R.num("0")
while R.bin("<",v1444,v1442) do
R.call(P["push_back"],v1443,R.call(v957,R.get(v1437,v1444)))
v1444 = R.assign(v1444,R.bin("+",v1444,R.num("1")))
end
local v1445 = R.bin("+",R.bin("+","{",R.call(P["join"],v1443,", ")),"}")
local v1446 = R.list()
local v1447 = R.list()
local v1448 = R.list()
R.call(P["push_back"],v1446,R.bin("+",R.bin("+","R.patternArgs(A,K,",v1445),",false,false)"))
v1444 = R.assign(v1444,R.num("0"))
while R.bin("<",v1444,v1442) do
local v1449 = R.call(v957,R.get(v1437,v1444))
local v1450 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1444)),", "),v1449),")")
local v1451 = R.call(v958,R.get(v1437,v1444),v1450,v1448,v1436)
if R.bin("!=",R.get(v1451,R.num("0")),"true") then
R.call(P["push_back"],v1446,R.get(v1451,R.num("0")))
end
for v1452 in R.iter(R.get(v1451,R.num("1"))) do
if true then
local v1453 = v1452

R.call(P["push_back"],v1447,v1453)
end end
v1444 = R.assign(v1444,R.bin("+",v1444,R.num("1")))
end
local v1454 = R.call(v941,v1435)
local v1455 = R.call(v941,R.bin("+",v1435,R.num("1")))
local v1456 = R.call(v941,R.bin("+",v1435,R.num("2")))
R.call(P["push_back"],v1432,R.bin("+",v1454,"do"))
R.call(P["push_back"],v1432,R.bin("+",v1455,"local G={}"))
R.call(P["push_back"],v1432,R.bin("+",R.bin("+",R.bin("+",v1455,"if "),R.call(P["join"],v1446," and "))," then"))
for v1457 in R.iter(v1447) do
if true then
local v1458 = v1457

R.call(P["push_back"],v1432,R.bin("+",v1456,v1458))
end end
local v1459 = R.list()
v1444 = R.assign(v1444,R.num("0"))
while R.bin("<",v1444,v1442) do
local v1460 = R.call(v957,R.get(v1437,v1444))
R.call(P["push_back"],v1459,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1444)),", "),v1460),")"))
v1444 = R.assign(v1444,R.bin("+",v1444,R.num("1")))
end
local v1461 = v1442
while R.bin("<",v1461,v1439) do
local v1462 = R.call(v956,R.get(v1437,v1461))
if R.bin("!=",R.get(v1462,R.num("0")),"pvar") then
R.call(v293["fail"],"default parameter must be a simple name")
end
local v1463 = R.get(v1462,R.num("1"))
local v1464 = R.call(v945,R.get(R.get(v1438,v1461),R.num("0")),v1436)
R.call(P["push_back"],v1432,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1456,"local v_"),R.call(v923,v1463))," = "),v1464))
R.call(P["push_back"],v1459,R.bin("+","v_",R.call(v923,v1463)))
v1461 = R.assign(v1461,R.bin("+",v1461,R.num("1")))
end
local v1465 = R.bin("+","R.call(",v1433)
if R.bin(">",R.call(P["len"],v1459),R.num("0")) then
v1465 = R.assign(v1465,R.bin("+",R.bin("+",v1465,", "),R.call(P["join"],v1459,", ")))
end
v1465 = R.assign(v1465,R.bin("+",v1465,")"))
R.call(P["push_back"],v1432,R.bin("+",R.bin("+",R.bin("+",v1456,"do return "),v1465)," end"))
R.call(P["push_back"],v1432,R.bin("+",v1455,"end"))
R.call(P["push_back"],v1432,R.bin("+",v1454,"end"))
v1442 = R.assign(v1442,R.bin("+",v1442,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_wrappers") end)
v911["cg_wrappers"] = v961
v962 = R.fn("collect_aliases",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1466 = R.patternArg(A,K,0,"stmts")

do
local v1467 = R.list()
for v1468 in R.iter(v1466) do
if true then
local v1469 = v1468

if R.bin("==",R.get(v1469,R.num("0")),"typedef") then
R.call(P["push_back"],v1467,R.list(R.get(v1469,R.num("1")),R.get(v1469,R.num("2")),R.call(v777["normalize_type_tokens"],R.get(v1469,R.num("3")))))
end
end end
do return v1467 end

end
return R.None
end end
error("no matching clause for collect_aliases") end)
v911["collect_aliases"] = v962
v963 = R.fn("clause_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","clause"},false,false) then
local v1470 = R.patternArg(A,K,0,"ctx")
local v1471 = R.patternArg(A,K,1,"clause")

do
local v1472 = R.list()
for v1473 in R.iter(R.get(v1471,R.num("0"))) do
if true then
local v1474 = v1473

R.call(v918,v1474,v1472)
end end
for v1475 in R.iter(R.get(v1471,R.num("1"))) do
if true then
local v1476 = v1475

if R.bin(">",R.call(P["len"],v1476),R.num("0")) then
R.call(v919,R.get(v1476,R.num("0")),v1472)
end
end end
R.call(v920,R.get(v1471,R.num("3")),v1472)
local v1477 = R.call(v930,v1470,v1472)
if R.bin(">",R.call(P["len"],v1471),R.num("5")) then
R.set(v1477,R.num("7"),R.get(v1471,R.num("5")))
else
R.set(v1477,R.num("7"),R.list())
end
if R.bin(">",R.call(P["len"],v1471),R.num("4")) then
R.set(v1477,R.num("8"),R.get(v1471,R.num("4")))
else
R.set(v1477,R.num("8"),R.list())
end
do return v1477 end

end
return R.None
end end
error("no matching clause for clause_ctx") end)
v911["clause_ctx"] = v963
v964 = R.fn("resolve_use_segments",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"segments","ctx"},false,false) then
local v1478 = R.patternArg(A,K,0,"segments")
local v1479 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1478),R.num("0")) then
do return R["None"] end
end
local v1480 = R.get(R.get(v1478,R.num("0")),R.num("1"))
local v1481 = ""
if R.bin("==",v1480,"FunTools") then
v1481 = R.assign(v1481,"R[\"FunTools\"]")
else
v1481 = R.assign(v1481,R.call(v925,v1479,v1480))
if R.bin("==",v1481,"") then
R.call(v293["fail"],R.bin("+","unknown module ",v1480))
end
end
if (R.bin("==",R.call(P["len"],v1478),R.num("1")) and R.bin("!=",v1480,"FunTools")) then
do return R["None"] end
end
local v1482 = R.num("1")
while R.bin("<",v1482,R.call(P["len"],v1478)) do
local v1483 = R.get(v1478,v1482)
local v1484 = R.get(v1483,R.num("0"))
if R.bin("==",v1484,"name") then
if R.bin("==",v1482,R.bin("-",R.call(P["len"],v1478),R.num("1"))) then
R.call(v926,v1479,R.get(v1483,R.num("1")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1481),", "),R.call(v935,R.get(v1483,R.num("1")))),")"))
else
v1481 = R.assign(v1481,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1481),", "),R.call(v935,R.get(v1483,R.num("1")))),")"))
end
elseif R.bin("==",v1484,"group") then
for v1485 in R.iter(R.get(v1483,R.num("1"))) do
if true then
local v1486 = v1485

R.call(v926,v1479,v1486,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1481),", "),R.call(v935,v1486)),")"))
end end
elseif R.bin("==",v1484,"all") then
R.call(v293["fail"],R.bin("+","use ... is not supported for module ",v1480))
end
v1482 = R.assign(v1482,R.bin("+",v1482,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_use_segments") end)
v911["resolve_use_segments"] = v964
v965 = R.fn("cg_module_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","table_var","body","level","ctx"},false,false) then
local v1487 = R.patternArg(A,K,0,"lines")
local v1488 = R.patternArg(A,K,1,"table_var")
local v1489 = R.patternArg(A,K,2,"body")
local v1490 = R.patternArg(A,K,3,"level")
local v1491 = R.patternArg(A,K,4,"ctx")

do
local v1492 = R.call(v941,v1490)
local v1493 = R.list()
for v1494 in R.iter(v1489) do
if true then
local v1495 = v1494

if R.bin("==",R.get(v1495,R.num("0")),"fun") then
local v1496 = R.call(v929,v1491,"fn")
R.call(v926,v1491,R.get(v1495,R.num("1")),v1496)
R.call(P["push_back"],v1493,R.bin("+","local ",v1496))
elseif R.bin("==",R.get(v1495,R.num("0")),"mod") then
local v1497 = R.call(v929,v1491,"mod")
R.call(v926,v1491,R.get(v1495,R.num("1")),v1497)
R.call(v928,v1491,R.get(v1495,R.num("1")),v1497)
R.call(P["push_back"],v1493,R.bin("+","local ",v1497))
end
end end
local v1498 = R.call(v921,R.call(v922,v1491,R.num("9")))
for v1499 in R.iter(R.call(v962,v1489)) do
if true then
local v1500 = v1499

R.call(P["push_back"],v1498,v1500)
end end
R.set(v1491,R.num("9"),v1498)
for v1501 in R.iter(v1489) do
if true then
local v1502 = v1501

if R.bin("==",R.get(v1502,R.num("0")),"use") then
R.call(v964,R.get(v1502,R.num("1")),v1491)
end
end end
for v1503 in R.iter(v1493) do
if true then
local v1504 = v1503

R.call(P["push_back"],v1487,R.bin("+",v1492,v1504))
end end
for v1505 in R.iter(v1489) do
if true then
local v1506 = v1505

local v1507 = R.get(v1506,R.num("0"))
if R.bin("==",v1507,"fun") then
local v1508 = R.call(v925,v1491,R.get(v1506,R.num("1")))
R.call(v966,v1487,v1506,v1508,v1491)
if (not R.call(v924,R.get(v1506,R.num("1")))) then
R.call(P["push_back"],v1487,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1492,v1488),"["),R.call(v935,R.get(v1506,R.num("1")))),"] = "),v1508))
end
elseif R.bin("==",v1507,"mod") then
R.call(v950,v1487,v1506,v1490,v1491)
local v1509 = R.call(v925,v1491,R.get(v1506,R.num("1")))
if (not R.call(v924,R.get(v1506,R.num("1")))) then
R.call(P["push_back"],v1487,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1492,v1488),"["),R.call(v935,R.get(v1506,R.num("1")))),"] = "),v1509))
end
elseif (R.bin("==",v1507,"use") or R.bin("==",v1507,"typedef")) then
do local unused = R["None"] end
elseif (R.bin("==",v1507,"decl") or R.bin("==",v1507,"decl_typed")) then
R.call(v950,v1487,v1506,v1490,v1491)
if (not R.call(v924,R.get(v1506,R.num("1")))) then
R.call(P["push_back"],v1487,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1492,v1488),"["),R.call(v935,R.get(v1506,R.num("1")))),"] = v_"),R.call(v923,R.get(v1506,R.num("1")))))
end
elseif R.bin("==",v1507,"assign") then
R.call(v950,v1487,v1506,v1490,v1491)
if (R.bin("==",R.get(R.get(v1506,R.num("1")),R.num("0")),"var") and (not R.call(v924,R.get(R.get(v1506,R.num("1")),R.num("1"))))) then
R.call(P["push_back"],v1487,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1492,v1488),"["),R.call(v935,R.get(R.get(v1506,R.num("1")),R.num("1")))),"] = v_"),R.call(v923,R.get(R.get(v1506,R.num("1")),R.num("1")))))
end
else
R.call(v950,v1487,v1506,v1490,v1491)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_module_body") end)
v911["cg_module_body"] = v965
v966 = R.fn("cg_fun_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","target","ctx"},false,false) then
local v1510 = R.patternArg(A,K,0,"lines")
local v1511 = R.patternArg(A,K,1,"node")
local v1512 = R.patternArg(A,K,2,"target")
local v1513 = R.patternArg(A,K,3,"ctx")

do
local v1514 = R.get(v1511,R.num("1"))
local v1515 = R.get(v1511,R.num("2"))
local v1516 = v1512
R.call(P["push_back"],v1510,R.bin("+",R.bin("+",R.bin("+",v1516," = R.fn("),R.call(v935,v1514)),", function(...) local A,K=R.args(...)"))
for v1517 in R.iter(v1515) do
if true then
local v1518 = v1517

local v1519 = R.call(v963,v1513,v1518)
R.call(v960,v1510,v1518,R.num("1"),v1519)
end end
for v1520 in R.iter(v1515) do
if true then
local v1521 = v1520

local v1522 = R.call(v963,v1513,v1521)
R.call(v961,v1510,v1516,v1521,R.num("1"),v1522)
end end
R.call(P["push_back"],v1510,R.bin("+",R.bin("+","    error(",R.call(v935,R.bin("+","no matching clause for ",v1514))),")"))
R.call(P["push_back"],v1510,"end)")
if (R.bin(">",R.call(P["len"],v1511),R.num("4")) and R.bin("!=",R.get(v1511,R.num("4")),"")) then
R.call(P["push_back"],v1510,R.bin("+",R.bin("+",v1512,"[R.atom(\"doc\")] = "),R.call(v935,R.get(v1511,R.num("4")))))
end
if R.bin(">",R.call(P["len"],v1511),R.num("3")) then
local v1523 = R.get(v1511,R.num("3"))
local v1524 = R.bin("-",R.call(P["len"],v1523),R.num("1"))
while R.bin(">=",v1524,R.num("0")) do
R.call(P["push_back"],v1510,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1512," = R.call("),R.call(v945,R.get(v1523,v1524),v1513)),", "),v1512),")"))
v1524 = R.assign(v1524,R.bin("-",v1524,R.num("1")))
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun_target") end)
v911["cg_fun_target"] = v966
v967 = R.fn("cg_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","prefix","ctx"},false,false) then
local v1525 = R.patternArg(A,K,0,"lines")
local v1526 = R.patternArg(A,K,1,"node")
local v1527 = R.patternArg(A,K,2,"prefix")
local v1528 = R.patternArg(A,K,3,"ctx")

do
R.call(v966,v1525,v1526,R.bin("+",v1527,R.get(v1526,R.num("1"))),v1528)
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun") end)
v911["cg_fun"] = v967
v968 = R.fn("gen_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","ctx"},false,false) then
local v1529 = R.patternArg(A,K,0,"stmts")
local v1530 = R.patternArg(A,K,1,"ctx")

do
R.set(v1530,R.num("0"),R.list())
for v1531 in R.iter(v1529) do
if true then
local v1532 = v1531

if R.bin("==",R.get(v1532,R.num("0")),"fun") then
R.call(P["push_back"],R.get(v1530,R.num("0")),R.get(v1532,R.num("1")))
end
end end
R.set(v1530,R.num("4"),R.list())
R.set(v1530,R.num("5"),R.list())
R.set(v1530,R.num("7"),R.list())
R.set(v1530,R.num("8"),R.list())
R.set(v1530,R.num("9"),R.list())
local v1533 = R.list()
for v1534 in R.iter(R.call(v922,v1530,R.num("15"))) do
if true then
local v1535 = v1534

R.call(P["push_back"],v1533,v1535)
end end
local v1536 = R.list()
for v1537 in R.iter(R.get(v1530,R.num("3"))) do
if true then
local v1538 = v1537

R.call(P["push_back"],v1536,R.list("mod",R.get(v1538,R.num("0")),R.get(v1538,R.num("1"))))
local v1539 = R.call(v929,v1530,"mod")
R.call(v928,v1530,R.get(v1538,R.num("0")),v1539)
R.call(v926,v1530,R.get(v1538,R.num("0")),v1539)
R.call(P["push_back"],v1533,R.bin("+","local ",v1539))
end end
for v1540 in R.iter(v1536) do
if true then
local v1541 = v1540

R.call(v950,v1533,v1541,R.num("0"),v1530)
end end
local v1542 = R.list()
for v1543 in R.iter(v1529) do
if true then
local v1544 = v1543

if (R.bin("==",R.get(v1544,R.num("0")),"decl") or R.bin("==",R.get(v1544,R.num("0")),"decl_typed")) then
R.call(v917,v1542,R.get(v1544,R.num("1")))
elseif R.bin("==",R.get(v1544,R.num("0")),"destructure") then
R.call(v918,R.get(v1544,R.num("1")),v1542)
end
end end
for v1545 in R.iter(v1542) do
if true then
local v1546 = v1545

R.call(P["push_back"],v1533,R.bin("+","local v_",R.call(v923,v1546)))
end end
for v1547 in R.iter(v1529) do
if true then
local v1548 = v1547

if (R.bin("==",R.get(v1548,R.num("0")),"mod") and R.bin("==",R.call(v927,v1530,R.get(v1548,R.num("1"))),"")) then
local v1549 = R.call(v929,v1530,"mod")
R.call(v928,v1530,R.get(v1548,R.num("1")),v1549)
R.call(v926,v1530,R.get(v1548,R.num("1")),v1549)
R.call(P["push_back"],v1533,R.bin("+","local ",v1549))
end
end end
R.set(v1530,R.num("9"),R.call(v962,v1529))
R.set(v1530,R.num("5"),R.list())
R.call(v920,v1529,R.get(v1530,R.num("5")))
for v1550 in R.iter(v1542) do
if true then
local v1551 = v1550

R.call(v917,R.get(v1530,R.num("5")),v1551)
end end
for v1552 in R.iter(v1529) do
if true then
local v1553 = v1552

if R.bin("==",R.get(v1553,R.num("0")),"use") then
R.call(v964,R.get(v1553,R.num("1")),v1530)
end
end end
for v1554 in R.iter(v1529) do
if true then
local v1555 = v1554

if R.bin("==",R.get(v1555,R.num("0")),"fun") then
R.call(v967,v1533,v1555,"simp_",v1530)
elseif R.bin("==",R.get(v1555,R.num("0")),"op") then
R.call(v966,v1533,v1555,R.bin("+",R.bin("+","R.ops[",R.call(v935,R.get(v1555,R.num("1")))),"]"),v1530)
else
R.call(v950,v1533,v1555,R.num("0"),v1530)
end
end end
do return R.call(P["join"],v1533,"\n") end

end
return R.None
end end
error("no matching clause for gen_program") end)
v911["gen_program"] = v968
end
local v1556 = {__module=true}
do
local v1557
v1557 = R.fn("runtime_bundle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","local R = {}\ndo\nlocal unpack = table.unpack or unpack\nlocal function pack(...) return {n = select('#', ...), ...} end\nlocal atoms = {}\nfunction R.atom(name)\n    if not atoms[name] then atoms[name] = {kind='Atom', name=name} end\n    return atoms[name]\nend\nfunction R.list(...) return {kind='List', ...} end\nfunction R.tuple(...) return {kind='Tuple', ...} end\nR.None = {kind='None', tag=true}\nfunction R.tag(name, ...)\n    if name == 'None' and select('#', ...) == 0 then return R.None end\n    return {kind=name, tag=true, ...}\nend\nfunction R.Ok(...) return R.tag('Ok', ...) end\nfunction R.Err(...) return R.tag('Err', ...) end\nfunction R.Some(...) return R.tag('Some', ...) end\n\n-- Numeric hooks are installed by the next chunk, not at runtime initialization.\nlocal function numeric(v) return R.numeric and R.numeric(v) or type(v)=='number' end\nlocal function less(a,b)\n    if R.compare and numeric(a) and numeric(b) then return R.compare(a,b)<0 end\n    return a<b\nend\nlocal function add(a,b)\n    if R.arith and numeric(a) and numeric(b) then return R.arith('+',a,b) end\n    return a+b\nend\nlocal function key(k)\n    if numeric(k) then return 'n' .. (R.numberKey and R.numberKey(k) or tostring(k)) end\n    if type(k)=='string' then return 's' .. k end\n    return k\nend\nlocal function index(i)\n    if type(i) ~= 'number' and numeric(i) then i = tonumber(R.numberKey(i)) end\n    assert(type(i)=='number' and i >= 0 and i % 1 == 0, 'expected nonnegative integer index')\n    return i\nend\n-- Keep index arithmetic separate: clx otherwise evaluates it for nonnumeric map keys.\nfunction R.offset(k) return index(k)+1 end\nfunction R.map(name, flat)\n    if type(name) ~= 'string' then return R.transform(name, flat) end\n    local m = {kind=name=='' and 'Map' or name, entries={}, order={}}\n    assert(#flat % 2 == 0, 'expected key/value pairs')\n    for i=1,#flat,2 do R.set(m, flat[i], flat[i+1]) end\n    return m\nend\nfunction R.get(o, k)\n    if type(o)=='string' then\n        local i = R.offset(k)\n        if i <= #o then return o:sub(i,i) end\n        return nil\n    end\n    if o.entries then\n        local e = o.entries[key(k)]\n        if e then return e.value end\n        return nil\n    end\n    if numeric(k) then return o[R.offset(k)] end\n    return o[k]\nend\nfunction R.set(o, k, v)\n    assert(v ~= nil, 'use None instead of nil')\n    if o.entries then\n        local id = key(k)\n        local e = o.entries[id]\n        if not e then\n            e = {key=k}\n            o.entries[id], o.order[#o.order+1] = e, e\n        end\n        e.value = v\n    else\n        local i = R.offset(k)\n        assert(o.kind=='List' and i <= #o, 'invalid list assignment')\n        o[i] = v\n    end\n    return v\nend\nfunction R.len(o) return type(o)=='table' and o.order and #o.order or #o end\nR.size = R.len\nfunction R.empty(o) return R.len(o)==0 end\nfunction R.is(o, kind, n)\n    return type(o)=='table' and o.kind==kind and (n==nil or R.len(o)==n)\nend\nlocal function equal(a,b,seen)\n    if rawequal(a,b) then return true end\n    if numeric(a) or numeric(b) then return numeric(a) and numeric(b) and key(a)==key(b) end\n    if type(a)~='table' or type(b)~='table' or not a.kind or a.kind~=b.kind then return false end\n    if a.tag~=b.tag or (not a.entries)~=(not b.entries) then return false end\n    if not (a.entries or a.tag or a.kind=='List' or a.kind=='Tuple') then return false end\n    if R.len(a)~=R.len(b) then return false end\n    if seen[a] and seen[a][b] then return true end\n    seen[a] = seen[a] or {}\n    seen[a][b] = true\n    if a.entries then\n        for id,e in pairs(a.entries) do\n            if not b.entries[id] or not equal(e.value,b.entries[id].value,seen) then return false end\n        end\n    else\n        for i=1,#a do if not equal(a[i],b[i],seen) then return false end end\n    end\n    return true\nend\nfunction R.eq(a,b) return equal(a,b,{}) end\nlocal function render(v,active)\n    if numeric(v) then return R.numberKey(v) end\n    if type(v)~='table' or not v.kind then return tostring(v) end\n    if active[v] then return '...' end\n    active[v] = true\n    local parts, left, right = {}, '(', ')'\n    if v.entries then\n        left, right = (v.kind=='Map' and '' or v.kind)..'{', '}'\n        for i,e in ipairs(v.order) do parts[i]=render(e.key,active)..': '..render(e.value,active) end\n    else\n        if v.tag then\n            left = v.kind..'('\n            if #v==0 then left,right=v.kind,'' end\n        elseif v.kind=='List' then left,right='[',']'\n        elseif v.kind=='Atom' then left,right='@'..v.name,''\n        elseif v.kind~='Tuple' then left,right='<'..v.kind..'>','' end\n        for i=1,#v do parts[i]=render(v[i],active) end\n    end\n    active[v]=nil\n    return left..table.concat(parts,', ')..right\nend\nfunction R.str(v) return render(v,{}) end\nfunction R.print(...)\n    local out = {}\n    for i=1,select('#',...) do out[i]=R.str(select(i,...)) end\n    print(table.concat(out,' '))\nend\n\nlocal tasks,current={},nil\nfunction R.generator(fn)\n    -- Capture a stable frame, not a parameter slot reused by clx on suspension.\n    local state={fn=fn}\n    local co = coroutine.create(function() state.fn(coroutine.yield) end)\n    return {kind='Generator', nextValue=function()\n        if coroutine.status(co)=='dead' then return nil end\n        while true do\n            local ok,v = coroutine.resume(co)\n            if not ok then error(v,0) end\n            if coroutine.status(co)=='dead' then return nil end\n            if not (current and current.wait) then return v end\n            -- Forward scheduler suspension through nested generator frames.\n            coroutine.yield()\n        end\n    end}\nend\nfunction R.iter(o)\n    if type(o)=='function' then return o end\n    if type(o)=='string' then return o:gmatch('.') end\n    if o.nextValue then return o.nextValue end\n    local i=0\n    return function()\n        i=i+1\n        if o.entries then\n            local e=o.order[i]\n            if e then return R.tuple(e.key,e.value) end\n            return nil\n        end\n        return o[i]\n    end\nend\nfunction R.enumerate(o,start)\n    return R.generator(function(emit)\n        local i=start or 0\n        for x in R.iter(o) do emit(R.tuple(i,x)); i=i+1 end\n    end)\nend\nfunction R.range(first,last,step)\n    if last==nil then first,last=0,first end\n    step=step or 1\n    assert(not R.eq(step,0),'zero range step')\n    return R.generator(function(emit)\n        local i, up=first,less(0,step)\n        while (up and less(i,last)) or (not up and less(last,i)) do\n            emit(i)\n            i=add(i,step)\n        end\n    end)\nend\nfunction R.collect(o)\n    local a=R.list()\n    for x in R.iter(o) do a[#a+1]=x end\n    return a\nend\nfunction R.transform(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then return R.Some(f(o[1])) end\n    if R.is(o,'Ok',1) then return R.Ok(f(o[1])) end\n    if R.is(o,'Err',1) then return o end\n    local a=R.list()\n    for x in R.iter(o) do R.push_back(a,f(x)) end\n    return a\nend\nfunction R.filter(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then if f(o[1]) then return o end return R.None end\n    local a=R.list()\n    for x in R.iter(o) do if f(x) then a[#a+1]=x end end\n    return a\nend\nfunction R.reduce(o,f,init)\n    local acc=init\n    for x in R.iter(o) do\n        if acc==nil then acc=x else acc=f(acc,x) end\n    end\n    return acc\nend\nfunction R.fold(o,init,f) return R.reduce(o,f,init) end\nfunction R.for_each(o,f) for x in R.iter(o) do f(x) end end\nR.foreach=R.for_each\nfunction R.any(o,f) for x in R.iter(o) do if f(x) then return true end end return false end\nfunction R.all(o,f) for x in R.iter(o) do if not f(x) then return false end end return true end\nfunction R.sum(o) return R.reduce(o,add,0) end\nfunction R.zip(a,b)\n    if a==R.None or R.is(a,'Some',1) or b==R.None or R.is(b,'Some',1) then\n        if R.is(a,'Some',1) and R.is(b,'Some',1) then return R.Some(R.tuple(a[1],b[1])) end\n        return R.None\n    end\n    local nextB=R.iter(b)\n    local out=R.list()\n    for x in R.iter(a) do\n        local y=nextB()\n        if y==nil then break end\n        out[#out+1]=R.tuple(x,y)\n    end\n    return out\nend\nfunction R.keys(m) return R.transform(m,function(p) return p[1] end) end\nfunction R.values(m) return R.transform(m,function(p) return p[2] end) end\n\n-- Vector capacity is a logical high-water mark; Lua manages physical storage.\nlocal function bound(a,i)\n    i=index(i)\n    assert(i<=#a,'index out of bounds')\n    return i\nend\nfunction R.at(a,i)\n    local v=R.get(a,i)\n    assert(v~=nil,'index out of bounds')\n    return v\nend\nfunction R.front(a) return R.at(a,0) end\nfunction R.back(a) return R.at(a,#a-1) end\nfunction R.capacity(a) return math.max(#a,a.cap or 0) end\nfunction R.reserve(a,n) a.cap=math.max(R.capacity(a),index(n)); return a end\nfunction R.shrink_to_fit(a) a.cap=#a; return a end\nfunction R.insert(a,i,v)\n    assert(v~=nil,'cannot insert nil')\n    table.insert(a,bound(a,i)+1,v)\n    return a\nend\nfunction R.push_back(a,v) return R.insert(a,#a,v) end\nfunction R.push_front(a,v) return R.insert(a,0,v) end\nR.push,R.append,R.emplace_back=R.push_back,R.push_back,R.push_back\nfunction R.remove(a,i)\n    R.reserve(a,#a)\n    R.at(a,i)\n    return table.remove(a,index(i)+1)\nend\nfunction R.pop_back(a) return R.remove(a,#a-1) end\nfunction R.pop_front(a) return R.remove(a,0) end\nR.pop=R.pop_back\nfunction R.erase(a,i,j)\n    if a.entries then\n        local id=key(i)\n        for p,e in ipairs(a.order) do\n            if e==a.entries[id] then table.remove(a.order,p); a.entries[id]=nil; break end\n        end\n        return a\n    end\n    i=bound(a,i)\n    j=bound(a,j or i+1)\n    assert(j>=i,'reversed erase range')\n    R.reserve(a,#a)\n    for p=i+1,#a do a[p]=a[p+j-i] end\n    return a\nend\nfunction R.clear(a)\n    if a.entries then a.entries,a.order={},{}; return a end\n    return R.erase(a,0,#a)\nend\nfunction R.resize(a,n,v)\n    n=index(n)\n    if n<#a then return R.erase(a,n,#a) end\n    if v==nil then v=R.None end\n    for i=#a+1,n do a[i]=v end\n    return a\nend\nfunction R.extend(a,b)\n    if a==b then b=R.collect(b) end\n    for x in R.iter(b) do a[#a+1]=x end\n    return a\nend\nfunction R.assign(a,b,v)\n    if a==b then return a end\n    R.clear(a)\n    if numeric(b) then return R.resize(a,b,v) end\n    return R.extend(a,b)\nend\nfunction R.slice(a,i,j)\n    if type(a)=='string' then\n        local n=#a\n        i=index(i or 0); j=index(j or n)\n        assert(j<=n,'string slice out of bounds')\n        assert(j>=i,'reversed string slice range')\n        return a:sub(i+1,j)\n    end\n    local out=R.list()\n    for p=bound(a,i or 0)+1,bound(a,j or #a) do out[#out+1]=a[p] end\n    return out\nend\nfunction R.swap(a,i,j)\n    if j==nil then\n        local tmp=R.collect(a)\n        R.assign(a,i); R.assign(i,tmp)\n    else\n        local x,y=R.at(a,i),R.at(a,j)\n        R.set(a,i,y); R.set(a,j,x)\n    end\n    return a\nend\nfunction R.reverse(a)\n    for i=1,math.floor(#a/2) do local j=#a-i+1; a[i],a[j]=a[j],a[i] end\n    return a\nend\nfunction R.sort(a,f)\n    if f then table.sort(a,function(x,y) return f(x,y) end) else table.sort(a,less) end\n    return a\nend\nfunction R.sorted(o,f) return R.sort(R.collect(o),f) end\nfunction R.find_if(o,f)\n    local i=0\n    for x in R.iter(o) do if f(x) then return i end; i=i+1 end\n    return -1\nend\nfunction R.find(o,v) return R.find_if(o,function(x) return R.eq(x,v) end) end\nfunction R.contains(o,v)\n    if type(o)=='string' then return type(v)=='string' and o:find(v,1,true)~=nil end\n    if type(o)=='table' and o.entries then return o.entries[key(v)]~=nil end\n    return R.find(o,v)~=-1\nend\nfunction R.count(o,v)\n    local n=0\n    for x in R.iter(o) do if R.eq(x,v) then n=n+1 end end\n    return n\nend\n\n-- FIFO queues with constant-time removal of losing select cases.\nlocal function push(q,node)\n    node.prev,node.owner=q.last,q\n    if q.last then q.last.next=node else q.first=node end\n    q.last=node\nend\nlocal function unlink(node)\n    local q=node.owner\n    if node.prev then node.prev.next=node.next else q.first=node.next end\n    if node.next then node.next.prev=node.prev else q.last=node.prev end\n    node.prev,node.next,node.owner=nil,nil,nil\nend\nlocal function cancel(w)\n    for _,node in ipairs(w) do unlink(node) end\nend\nlocal function register(w,q,i,v)\n    local node={waiter=w,i=i,value=v}\n    w[#w+1]=node\n    push(q,node)\nend\nlocal function wake(node,value,err)\n    local w=node.waiter\n    cancel(w)\n    w.i,w.value,w.err=node.i,value,err\n    if w.task then push(tasks,w.task) end\nend\nlocal function tick()\n    local t=tasks.first\n    unlink(t)\n    current=t\n    local result=pack(coroutine.resume(t.co))\n    current=nil\n    if coroutine.status(t.co)=='dead' then\n        t.result=result\n        while t.joiners.first do wake(t.joiners.first) end\n    elseif not t.wait then push(tasks,t) end\nend\nlocal function park(w)\n    if current then\n        -- Generator frames forward this suspension to the task coroutine.\n        current.wait=w\n        coroutine.yield()\n        current.wait=nil\n    else\n        while not w.i do\n            if not tasks.first then\n                cancel(w)\n                error('cooperative scheduler deadlock')\n            end\n            tick()\n        end\n    end\n    if w.err then error(w.err,0) end\n    return w.i,w.value\nend\nfunction R.spawn(fn,...)\n    local args=pack(...)\n    args.fn=fn\n    local t={kind='Task',joiners={},co=coroutine.create(function() return args.fn(unpack(args,1,args.n)) end)}\n    push(tasks,t)\n    return t\nend\nfunction R.join(t)\n    if not t.result then\n        local w={task=current}\n        register(w,t.joiners,1)\n        park(w)\n    end\n    local r=t.result\n    if not r[1] then error(r[2],0) end\n    return unpack(r,2,r.n)\nend\nfunction R.yield(...)\n    local co,main=coroutine.running()\n    if co and not main then return coroutine.yield(...) end\n    if tasks.first then tick() end\nend\nfunction R.channel(cap)\n    return {kind='Channel',limit=cap and index(cap) or math.huge,head=1,tail=0,queue={},send={},recv={}}\nend\nfunction R.chan(n) return R.channel(n or 0) end\nlocal function buffer(c,v)\n    c.tail=c.tail+1\n    c.queue[c.tail]=v\nend\nlocal function trySend(c,v)\n    assert(not c.closed,'closed channel')\n    if c.recv.first then wake(c.recv.first,v)\n    elseif c.tail-c.head+1<c.limit then buffer(c,v)\n    else return false end\n    return true\nend\nlocal function tryRecv(c)\n    local sender=c.send.first\n    if c.head<=c.tail then\n        local v=c.queue[c.head]\n        c.queue[c.head],c.head=nil,c.head+1\n        -- Reserve the freed slot before another sender can overtake this one.\n        if sender then buffer(c,sender.value); wake(sender) end\n        return true,v\n    end\n    if sender then wake(sender); return true,sender.value end\n    return c.closed,nil\nend\nfunction R.send(c,v)\n    assert(v~=nil,'cannot send nil')\n    if not trySend(c,v) then\n        local w={task=current}\n        register(w,c.send,1,v)\n        park(w)\n    end\nend\nfunction R.recv(c)\n    local ok,v=tryRecv(c)\n    if ok then return v end\n    local w={task=current}\n    register(w,c.recv,1)\n    local _,value=park(w)\n    return value\nend\nR.receive=R.recv\nfunction R.select(cases,hasDefault)\n    for _,case in ipairs(cases) do\n        assert(case[1]=='recv' or case[1]=='send','invalid select operation')\n        assert(case[2].kind=='Channel','expected channel')\n        assert(case[1]~='send' or case[3]~=nil,'cannot send nil')\n    end\n    -- Probe before registering so a select cannot rendezvous with itself.\n    for i,case in ipairs(cases) do\n        if case[1]=='recv' then\n            local ok,v=tryRecv(case[2])\n            if ok then return i,v end\n        elseif trySend(case[2],case[3]) then return i,nil end\n    end\n    if hasDefault then return 0,nil end\n    local w={task=current}\n    for i,case in ipairs(cases) do register(w,case[2][case[1]],i,case[3]) end\n    return park(w)\nend\nfunction R.close(c)\n    c.closed=true\n    while c.recv.first do wake(c.recv.first) end\n    while c.send.first do wake(c.send.first,nil,'closed channel') end\nend\n\nlocal ffi\nlocal function native()\n    if not ffi then\n        local ok,mod=pcall(require,'ffi')\n        assert(ok,'C interop requires LuaJIT ffi')\n        ffi=mod\n    end\n    return ffi\nend\nfunction R.cdef(decl) return native().cdef(decl) end\nfunction R.loadlib(name) return native().load(name) end\nfunction R.cstr(ptr) return native().string(ptr) end\n-- FFI returns 64-bit integers as cdata. Convert them to Simp numbers.\nfunction R.cvalue(v)\n    if type(v)~='cdata' then return v end\n    local s=tostring(v)\n    local digits=s:match('^(-?%d+)LL$') or s:match('^(-?%d+)ULL$')\n    if digits then return R.num(digits) end\n    return v\nend\n-- C takes machine numbers: convert arbitrary-precision values at the boundary.\nlocal function cplain(v)\n    if type(v)=='table' and R.numeric(v) then return tonumber(R.numberKey(v)) end\n    return v\nend\nfunction R.cargs(...)\n    local n=select('#',...)\n    local a={}\n    for i=1,n do a[i]=cplain((select(i,...))) end\n    return unpack(a,1,n)\nend\nlocal common_cdefs_ready=false\nlocal function ensure_common_cdefs()\n    if common_cdefs_ready then return end\n    native().cdef[[\nint abs(int);\nlong labs(long);\ndouble fabs(double);\ndouble sqrt(double);\ndouble pow(double, double);\ndouble floor(double);\ndouble ceil(double);\ndouble exp(double);\ndouble log(double);\ndouble sin(double);\ndouble cos(double);\ndouble tan(double);\nsize_t strlen(const char *);\nint strcmp(const char *, const char *);\nint toupper(int);\nint tolower(int);\n]]\n    common_cdefs_ready=true\nend\nR.C=setmetatable({}, {\n    __index=function(_,name) return function(...) ensure_common_cdefs(); return R.cvalue(native().C[name](R.cargs(...))) end end,\n    __call=function(_,name,...) ensure_common_cdefs(); return R.cvalue(native().C[name](R.cargs(...))) end\n})\nend\n\n-- Embedded after local R = {}. Magnitudes are unsigned decimal strings;\n-- scale counts fractional places. Keep native results short enough that\n-- LuaJIT's default tostring never rounds them or switches to exponent form.\ndo\n    local mt = {}\n    local function trim(s)\n        local i = s:find('[^0]')\n        return i and s:sub(i) or '0'\n    end\n\n    local function pad(s, n)\n        if s == '0' or n == 0 then return s end\n        return s .. string.rep('0', n)\n    end\n\n    local function make(sign, digits, scale)\n        digits = trim(digits)\n        if digits == '0' then return 0 end\n        if scale < 0 then\n            digits, scale = pad(digits, -scale), 0\n        elseif scale > 0 then\n            local last = #digits\n            while scale > 0 and digits:byte(last) == 48 do\n                last, scale = last - 1, scale - 1\n            end\n            digits = digits:sub(1, last)\n        end\n        if scale == 0 and #digits <= 14 then return sign * tonumber(digits) end\n        return setmetatable({sign = sign, digits = digits, scale = scale}, mt)\n    end\n\n    function R.num(s)\n        if type(s) ~= 'string' then error('expected numeric string') end\n        local body, exp = s:match('^([+-]?[%d.]+)[eE]([+-]?%d+)$')\n        local prefix, whole, frac = (body or s):match('^([+-]?)(%d*)%.?(%d*)$')\n        if not prefix or whole .. frac == '' then error('invalid number: ' .. s) end\n        exp = tonumber(exp or '0')\n        if exp < -1000000 or exp > 1000000 then error('decimal exponent out of range') end\n        return make(prefix == '-' and -1 or 1, whole .. frac, #frac - exp)\n    end\n\n    function R.numeric(v)\n        if type(v) == 'number' then return v > -math.huge and v < math.huge end\n        return type(v) == 'table' and getmetatable(v) == mt\n    end\n\n    local function parts(v)\n        if not R.numeric(v) then error('expected finite number') end\n        if type(v) == 'table' then return v.sign, v.digits, v.scale end\n        if v == 0 then return 1, '0', 0 end\n        if v % 1 ~= 0 then return parts(R.num(tostring(v))) end\n        local s = math.type and math.type(v) == 'integer' and tostring(v) or string.format('%.0f', v)\n        if v < 0 then return -1, s:sub(2), 0 end\n        return 1, s, 0\n    end\n\n    function R.numberKey(v)\n        local sign, d, k = parts(v)\n        if k >= #d then\n            d = '0.' .. string.rep('0', k - #d) .. d\n        elseif k > 0 then\n            d = d:sub(1, #d-k) .. '.' .. d:sub(#d-k+1)\n        end\n        return (sign < 0 and '-' or '') .. d\n    end\n\n    local function cmp(a, b)\n        if #a ~= #b then return #a < #b and -1 or 1 end\n        if a == b then return 0 end\n        return a < b and -1 or 1\n    end\n\n    local function align(a, i, b, j)\n        local k = math.max(i, j)\n        return pad(a, k-i), pad(b, k-j), k\n    end\n\n    function R.compare(x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if s ~= t then return s end\n        return s * cmp(align(a, i, b, j))\n    end\n\n    function R.neg(x)\n        local s, a, i = parts(x)\n        return make(-s, a, i)\n    end\n\n    -- Compute a + direction*b, with a >= b for subtraction.\n    local function combine(a, b, direction)\n        local out, carry = {}, 0\n        local n = math.max(#a, #b)\n        for p = 0, n-1 do\n            local x = p < #a and a:byte(#a-p)-48 or 0\n            local y = p < #b and b:byte(#b-p)-48 or 0\n            local z = x + direction*y + carry\n            out[n-p+1] = string.char(48 + z%10)\n            carry = math.floor(z/10)\n        end\n        out[1] = carry == 1 and '1' or ''\n        return trim(table.concat(out))\n    end\n\n    -- Base 10^6 keeps each multiply-accumulate below 2^53 on LuaJIT.\n    local function chunks(d)\n        local v = {}\n        for i = #d, 1, -6 do v[#v+1] = tonumber(d:sub(math.max(1, i-5), i)) end\n        return v\n    end\n\n    local function mul(a, b)\n        if a == '0' or b == '0' then return '0' end\n        local x, y, out = chunks(a), chunks(b), {}\n        for i = 1, #x do\n            local carry = 0\n            for j = 1, #y do\n                local p = i+j-1\n                local z = x[i]*y[j] + (out[p] or 0) + carry\n                out[p], carry = z%1000000, math.floor(z/1000000)\n            end\n            out[i+#y] = carry\n        end\n        local text = {}\n        for i = #out, 1, -1 do text[#text+1] = string.format('%06d', out[i]) end\n        return trim(table.concat(text))\n    end\n\n    local function divide(a, b, fractional)\n        if b == '0' then error('division by zero') end\n        local multiples = {[0] = '0', b}\n        for n = 2, 9 do multiples[n] = combine(multiples[n-1], b, 1) end\n        local rem, out = '0', {}\n        local function step(d)\n            rem = trim(rem .. d)\n            local n = 9\n            while cmp(rem, multiples[n]) < 0 do n = n-1 end\n            if n > 0 then rem = combine(rem, multiples[n], -1) end\n            out[#out+1] = string.char(48+n)\n        end\n        for p = 1, #a do step(a:sub(p,p)) end\n        local q = trim(table.concat(out))\n        if not fractional or rem == '0' then return q, rem, 0 end\n\n        -- A terminating reduced denominator divides 10^k for k <= log2(b).\n        -- Continue far enough to distinguish it from a repeating quotient.\n        local limit = math.max(4*#b, #b+34)\n        out = {}\n        while rem ~= '0' and #out < limit do step('0') end\n        local frac = table.concat(out)\n        if rem ~= '0' then\n            if #q > 34 then return pad(q:sub(1,34), #q-34), rem, 0 end\n            local places = q == '0' and frac:find('[^0]')+33 or 34-#q\n            frac = frac:sub(1, places)\n        end\n        return q .. frac, rem, #frac\n    end\n\n    local function power(x, sign, exponent, scale)\n        if scale ~= 0 then error('expected integer exponent') end\n        if exponent == '0' then return 1 end\n        if R.compare(x, 0) == 0 then\n            if sign < 0 then error('division by zero') end\n            return 0\n        end\n        if R.compare(x, 1) == 0 then return 1 end\n        if R.compare(x, -1) == 0 then return exponent:byte(-1)%2 == 0 and 1 or -1 end\n        local n = tonumber(exponent)\n        if n > 9007199254740991 then error('power exponent out of range') end\n        local result = 1\n        while n > 0 do\n            if n%2 == 1 then result = R.arith('*', result, x) end\n            n = math.floor(n/2)\n            if n > 0 then x = R.arith('*', x, x) end\n        end\n        if sign < 0 then return R.arith('/', 1, result) end\n        return result\n    end\n\n    function R.arith(op, x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if op == '*' then return make(s*t, mul(a,b), i+j) end\n        if op == '^' or op == '**' then return power(x, t, b, j) end\n        local k\n        a, b, k = align(a, i, b, j)\n        if op == '+' or op == '-' then\n            if op == '-' then t = -t end\n            if s == t then return make(s, combine(a,b,1), k) end\n            if cmp(a,b) < 0 then return make(t, combine(b,a,-1), k) end\n            return make(s, combine(a,b,-1), k)\n        end\n        if op == '/' or op == '//' or op == '%' then\n            local q, r, places = divide(a, b, op == '/')\n            if op == '/' then return make(s*t, q, places) end\n            if s ~= t and r ~= '0' then\n                q, r = combine(q,'1',1), combine(b,r,-1)\n            end\n            if op == '%' then return make(t, r, k) end\n            return make(s*t, q, 0)\n        end\n        error('unknown arithmetic operator: ' .. tostring(op))\n    end\n\n    function R.abs(x)\n        if R.compare(x,0) < 0 then return R.neg(x) end\n        return x\n    end\n    function R.min(x,y)\n        if R.compare(x,y) <= 0 then return x end\n        return y\n    end\n    function R.max(x,y)\n        if R.compare(x,y) >= 0 then return x end\n        return y\n    end\n    function R.clamp(x,lo,hi)\n        assert(R.compare(lo,hi) <= 0,'clamp bounds reversed')\n        if R.compare(x,lo) < 0 then return lo end\n        if R.compare(x,hi) > 0 then return hi end\n        return x\n    end\n    function R.floor(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s < 0 and -1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s < 0 and frac:find('[^0]') then return R.arith('-',v,1) end\n        return v\n    end\n    function R.ceil(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s > 0 and 1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s > 0 and frac:find('[^0]') then return R.arith('+',v,1) end\n        return v\n    end\n    function R.round(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        local whole = #a > k and a:sub(1,#a-k) or '0'\n        local frac = #a > k and a:sub(#a-k+1) or string.rep('0',k-#a)..a\n        local v = make(1,whole,0)\n        if frac:byte(1) >= 53 then v = R.arith('+',v,1) end\n        if s < 0 then return R.neg(v) end\n        return v\n    end\n    function R.gcd(a,b)\n        local _,_,ka = parts(a); local _,_,kb = parts(b)\n        assert(ka == 0 and kb == 0,'gcd expects integers')\n        local x,y = R.abs(a),R.abs(b)\n        while R.compare(y,0) ~= 0 do\n            local r = R.arith('%',x,y)\n            x,y = y,R.abs(r)\n        end\n        return x\n    end\n    function R.divmod(a,b)\n        return R.tuple(R.arith('//',a,b), R.arith('%',a,b))\n    end\n    function R.sqrt(x)\n        if R.compare(x,0) < 0 then error('sqrt of negative number') end\n        if R.compare(x,0) == 0 then return 0 end\n        local approx = tonumber(R.numberKey(x))\n        if not approx or approx == math.huge then error('number out of range for sqrt') end\n        local y = R.num(string.format('%.17g',math.sqrt(approx)))\n        for _=1,8 do y = R.arith('/',R.arith('+',y,R.arith('/',x,y)),2) end\n        return y\n    end\n    function R.pow(x,y) return R.arith('^',x,y) end\n    function R.parse_int(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?%d+$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.parse_decimal(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?[%d%.]+[eE]?[+-]?%d*$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.random() return math.random() end\n    function R.random_int(lo,hi)\n        local a,b = tonumber(R.numberKey(lo)),tonumber(R.numberKey(hi))\n        assert(a and b and a <= b,'invalid random range')\n        return math.random(a,b)\n    end\n    function R.random_seed(seed)\n        math.randomseed(tonumber(R.numberKey(seed)))\n        return R.None\n    end\n\n    mt.__tostring, mt.__unm = R.numberKey, R.neg\n    mt.__eq = function(a,b) return R.compare(a,b) == 0 end\n    mt.__lt = function(a,b) return R.compare(a,b) < 0 end\n    mt.__le = function(a,b) return R.compare(a,b) <= 0 end\n    for name, op in pairs({__add='+', __sub='-', __mul='*', __div='/', __idiv='//', __mod='%', __pow='^'}) do\n        mt[name] = function(a,b) return R.arith(op,a,b) end\n    end\nend\n\ndo\nlocal unpack = table.unpack or unpack\nlocal spread, kw, named = {}, {}, {}\nfunction R.spread(list) return setmetatable({list}, spread) end\nfunction R.kw(map) return setmetatable({map}, kw) end\nfunction R.named(name,value) return setmetatable({name,value}, named) end\n\nfunction R.args(...)\n    local a,k = R.list(), R.map('',{})\n    local function keyword(name,value)\n        assert(type(name)=='string', 'expected string keyword')\n        assert(R.get(k,name)==nil, 'duplicate keyword: '..name)\n        R.set(k,name,value)\n    end\n    for i=1,select('#',...) do\n        local v = select(i,...)\n        local marker = getmetatable(v)\n        if marker==spread then\n            assert(R.is(v[1],'List') or R.is(v[1],'Tuple'), 'expected list to spread')\n            for _,x in ipairs(v[1]) do a[#a+1]=x end\n        elseif marker==kw then\n            assert(type(v[1])=='table' and v[1].entries, 'expected keyword map')\n            for _,e in ipairs(v[1].order) do keyword(e.key,e.value) end\n        elseif marker==named then\n            keyword(v[1],v[2])\n        else\n            assert(v~=nil, 'use None instead of nil')\n            a[#a+1]=v\n        end\n    end\n    return a,k\nend\n\n-- Keep keywords marked so forwarding through a vararg wrapper is lossless.\nfunction R.call(fn,...)\n    for i=1,select('#',...) do\n        local marker = getmetatable((select(i,...)))\n        if marker==spread or marker==kw or marker==named then\n            local a,k = R.args(...)\n            if #k.order>0 then a[#a+1]=R.kw(k) end\n            return fn(unpack(a))\n        end\n    end\n    return fn(...)\nend\n\nlocal callable = {__call=function(self,...) return R.call(self.fn,...) end}\nlocal nameKey,docKey,wrappedKey = R.atom('name'),R.atom('doc'),R.atom('wrapped')\nfunction R.fn(name,fn,doc)\n    return setmetatable({kind='Fn',fn=R.catch(fn),[nameKey]=name,[docKey]=doc or R.None,[wrappedKey]=R.None}, callable)\nend\nR.FunTools = {__module=true}\nfunction R.FunTools.wraps(original)\n    return function(wrapper)\n        if type(wrapper)=='function' then wrapper=R.fn(original[nameKey],wrapper) end\n        wrapper[nameKey],wrapper[docKey],wrapper[wrappedKey] = original[nameKey],original[docKey],original\n        return wrapper\n    end\nend\nfunction R.field(v,name)\n    if v.__module then\n        assert(v[name]~=nil,'unknown field: '..name)\n        return v[name]\n    end\n    return R.get(v,R.atom(name))\nend\nfunction R.dot(receiver,name,fallback,...)\n    if receiver==R.C then return R.call(R.C[name],...) end\n    if type(receiver)=='table' and receiver.__module then\n        assert(name:sub(1,1)~='_', 'private module field: '..name)\n        local field = R.get(receiver,name)\n        assert(field~=nil, 'unknown module field: '..name)\n        return R.call(field,...)\n    end\n    if type(receiver)=='table' and (receiver.entries or receiver.kind=='Fn') then\n        local field=R.get(receiver,R.atom(name))\n        if field~=nil then return R.call(field,...) end\n    end\n    return R.call(fallback,receiver,...)\nend\n\nlocal function kind(v)\n    if R.numeric(v) then return 'Num' end\n    local t = type(v)\n    if t=='table' then return rawget(v,'kind') or t end\n    if t=='string' then return 'Str' end\n    if t=='boolean' then return 'Bool' end\n    if t=='function' then return 'Fn' end\n    return t\nend\n\n-- Split only outside nested generic arguments.\nlocal function split(s,sep)\n    local parts,start,depth = {},1,0\n    for i=1,#s do\n        local c=s:sub(i,i)\n        if c=='[' or c=='<' or c=='{' then depth=depth+1\n        elseif c==']' or c=='>' or c=='}' then depth=depth-1\n        elseif depth==0 and c==sep then\n            parts[#parts+1]=s:sub(start,i-1)\n            start=i+1\n        end\n    end\n    parts[#parts+1]=s:sub(start)\n    return parts\nend\nlocal function isChar(v)\n    return type(v)=='string' and v:match('^[%z\\1-\\127\\194-\\244][\\128-\\191]*$')~=nil\nend\nlocal function dynamicType(v)\n    local t=kind(v)\n    if t=='Num' then return R.numberKey(v):find('%.') and 'Decimal' or 'Int' end\n    if t=='Str' and isChar(v) then return 'Char' end\n    return t\nend\nlocal function matches(v,s,G)\n    local union=split(s,'|')\n    if #union>1 then\n        -- Only commit bindings from a successful alternative.\n        for _,alt in ipairs(union) do\n            local trial=setmetatable({}, {__index=G})\n            if matches(v,alt,trial) then\n                for name,t in pairs(trial) do G[name]=t end\n                return true\n            end\n        end\n        return false\n    end\n    local record,keys=s:match('^([%w_]+)%%{(.*)}$')\n    if record then\n        if kind(v)~=record or type(v)~='table' or not v.entries then return false end\n        local required,extras={},{}\n        for k in keys:gmatch('[^,]+') do\n            local prefix=k:sub(1,1)\n            if prefix==\"'\" then extras[#extras+1]=k\n            else\n                local key\n                if prefix=='@' then key=R.atom(k:sub(2))\n                else key=k:sub(2):gsub('..',function(pair) return string.char(tonumber(pair,16)) end) end\n                if R.get(v,key)==nil then return false end\n                required[key]=true\n            end\n        end\n        if #extras==0 then return true end\n        local function accepts(extra,t)\n            local g=G[extra]\n            if g==nil then return true end\n            if type(g)=='string' then return g==t end\n            if type(g)=='table' then return g[t]==true end\n            return false\n        end\n        local function repr(key)\n            if type(key)=='string' then return 's'..key end\n            if R.numeric(key) then return 'n'..R.numberKey(key) end\n            if type(key)=='table' and key.kind=='Atom' then return 'a'..key.name end\n            return type(key)..R.str(key)\n        end\n        local available={}\n        for _,e in ipairs(v.order) do\n            if not required[e.key] then\n                available[#available+1]={key=e.key,type=dynamicType(e.key)}\n            end\n        end\n        table.sort(available,function(a,b)\n            if a.type~=b.type then return a.type<b.type end\n            return repr(a.key)<repr(b.key)\n        end)\n        local assignment,used,results={},{},{}\n        local found=false\n        local function search(pos)\n            if pos>#extras then\n                found=true\n                for i,extra in ipairs(extras) do\n                    local set=results[extra]\n                    if not set then set={}; results[extra]=set end\n                    set[assignment[i]]=true\n                end\n                return\n            end\n            local extra=extras[pos]\n            for idx,cand in ipairs(available) do\n                if not used[idx] and accepts(extra,cand.type) then\n                    used[idx]=true\n                    assignment[pos]=cand.type\n                    search(pos+1)\n                    used[idx]=false\n                    assignment[pos]=nil\n                end\n            end\n        end\n        search(1)\n        if not found then return false end\n        for extra,set in pairs(results) do G[extra]=set end\n        return true\n    end\n    local base,args=s:match('^([%w_]+)%[(.*)%]$')\n    if not base then base,args=s:match('^([%w_]+)<(.*)>$') end\n    if not base then base,args=s:match(\"^([%w_]+)('[%w_]+)$\") end\n    base=base or s\n    if base=='Any' then return true end\n    if base:sub(1,1)==\"'\" then\n        local t=dynamicType(v)\n        if type(G[base])=='table' then\n            if not G[base][t] then return false end\n            G[base]=t\n            return true\n        end\n        if G[base] then return G[base]==t end\n        G[base]=t\n        return true\n    end\n    if base=='Option' then return v==R.None or (R.is(v,'Some',1) and (not args or matches(v[1],args,G))) end\n    if base=='Result' then return R.is(v,'Ok',1) or R.is(v,'Err',1) end\n    if base=='Decimal' then return R.numeric(v) end\n    if base=='Char' then return isChar(v) end\n    if base=='Number' then return R.numeric(v) end\n    if base=='Int' then return R.numeric(v) and not R.numberKey(v):find('%.') end\n    if kind(v)~=base then return false end\n    if not args then return true end\n    local types=split(args,',')\n    if base=='List' then\n        if #types~=1 then return false end\n        for _,x in ipairs(v) do if not matches(x,types[1],G) then return false end end\n    elseif base=='Map' then\n        if #types~=2 then return false end\n        for _,e in ipairs(v.order) do\n            if not matches(e.key,types[1],G) or not matches(e.value,types[2],G) then return false end\n        end\n    elseif base=='Tuple' then\n        if #types~=#v then return false end\n        for i,t in ipairs(types) do if not matches(v[i],t,G) then return false end end\n    end\n    return true\nend\nfunction R.typed(value,s,G,label)\n    assert(matches(value,(s:gsub('%s+','')),G or {}), 'expected '..(label or s)..', got '..kind(value))\n    return value\nend\nR.listAssign = R.assign\nfunction R.assign(old,new)\n    assert(kind(old)==kind(new), 'cannot assign '..kind(new)..' to '..kind(old))\n    return new\nend\n\nR.ops = {}\nlocal active = setmetatable({}, {__mode='k'})\nfunction R.bin(op,a,b)\n    local fn=R.ops[op]\n    if fn then\n        -- Re-entering the same operator from its overload uses the built-in.\n        local thread=coroutine.running() or R\n        local busy=active[thread] or {}\n        if not busy[op] then\n            active[thread],busy[op]=busy,true\n            local ok,result=pcall(R.call,fn,a,b)\n            busy[op]=nil\n            if not ok then error(result,0) end\n            return result\n        end\n    end\n    if op=='in' then return R.contains(b,a) end\n        if op=='is' then return rawequal(a,b) end\n        if op=='==' then return R.eq(a,b) end\n    if op=='!=' or op=='~=' then return not R.eq(a,b) end\n    local cmp\n    if R.numeric(a) and R.numeric(b) then\n        if op~='<' and op~='>' and op~='<=' and op~='>=' then return R.arith(op,a,b) end\n        cmp=R.compare(a,b)\n    elseif type(a)=='string' and type(b)=='string' then\n        if op=='+' or op=='..' then return a..b end\n        if op=='/' then\n            if a=='' then return b end\n            return (a:gsub('/+$',''))..'/'..(b:gsub('^/+',''))\n        end\n        cmp=a==b and 0 or (a<b and -1 or 1)\n    end\n    if cmp then\n        if op=='<' then return cmp<0 end\n        if op=='>' then return cmp>0 end\n        if op=='<=' then return cmp<=0 end\n        if op=='>=' then return cmp>=0 end\n    end\n    error('unsupported operator: '..kind(a)..' '..op..' '..kind(b))\nend\n\n-- ",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"?"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," raises an unwind marker that R.catch turns into an early return from\n-- the innermost R.fn call. This keeps ? usable inside short-circuit\n-- expressions, arguments, closures and if-expressions.\nlocal unwind = {}\nfunction R.propagate(v)\n    if R.is(v,'Err') or v==R.None then\n        error({[unwind]=true,value=v},0)\n    end\n    assert(R.is(v,'Ok',1) or R.is(v,'Some',1),'expected Result or Option')\n    return v[1]\nend\nfunction R.catch(fn)\n    return function(...)\n        local ok,value=pcall(fn,...)\n        if ok then return value end\n        if type(value)=='table' and value[unwind] then return value.value end\n        error(value,0)\n    end\nend\nend\n\n-- Higher-level pure Lua standard library used by the implicit Prelude.\ndo\nlocal task_join = R.join\nlocal function kind(v) return type(v)=='table' and v.kind or nil end\nlocal function is_some(v) return R.is(v,'Some',1) end\nlocal function is_ok(v) return R.is(v,'Ok',1) end\nlocal function is_err(v) return R.is(v,'Err',1) end\nlocal function present(v) return is_some(v) or is_ok(v) end\nlocal function message(v)\n    if type(v)=='string' then return v end\n    return R.str(v)\nend\nlocal function order(a,b)\n    if R.numeric(a) and R.numeric(b) then return R.compare(a,b) end\n    if a < b then return -1 end\n    if a > b then return 1 end\n    return 0\nend\nlocal function utf8chars(s)\n    local out = {}\n    local i,n = 1,#s\n    while i <= n do\n        local b = s:byte(i)\n        local width = 1\n        if b >= 240 then width = 4 elseif b >= 224 then width = 3 elseif b >= 192 then width = 2 end\n        if i + width - 1 > n then width = 1 end\n        out[#out+1] = s:sub(i,i+width-1)\n        i = i + width\n    end\n    return out\nend\n\n-- ---- strings ----\nfunction R.split(text, separator)\n    assert(type(text)=='string' and type(separator)=='string','split expects strings')\n    local out = R.list()\n    if separator == '' then\n        out = utf8chars(text)\n        return out\n    end\n    local pos = 1\n    while true do\n        local first,last = text:find(separator,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        pos = last + 1\n    end\n    return out\nend\nfunction R.join(items, separator)\n    if separator == nil then return task_join(items) end\n    assert(type(separator)=='string','join separator must be a string')\n    local parts = {}\n    local i = 0\n    for value in R.iter(items) do\n        i = i + 1\n        parts[i] = type(value)=='string' and value or R.str(value)\n    end\n    return table.concat(parts,separator)\nend\nfunction R.lower(text)\n    assert(type(text)=='string','lower expects a string')\n    return string.lower(text)\nend\nfunction R.upper(text)\n    assert(type(text)=='string','upper expects a string')\n    return string.upper(text)\nend\nfunction R.trim(text)\n    assert(type(text)=='string','trim expects a string')\n    return (text:gsub('^%s+',''):gsub('%s+$',''))\nend\nfunction R.trim_start(text)\n    assert(type(text)=='string','trim_start expects a string')\n    return (text:gsub('^%s+',''))\nend\nfunction R.trim_end(text)\n    assert(type(text)=='string','trim_end expects a string')\n    return (text:gsub('%s+$',''))\nend\nfunction R.starts_with(text,prefix)\n    assert(type(text)=='string' and type(prefix)=='string','starts_with expects strings')\n    return text:sub(1,#prefix) == prefix\nend\nfunction R.ends_with(text,suffix)\n    assert(type(text)=='string' and type(suffix)=='string','ends_with expects strings')\n    return suffix == '' or text:sub(#text-#suffix+1) == suffix\nend\nfunction R.replace(text,old,new)\n    assert(type(text)=='string' and type(old)=='string' and type(new)=='string','replace expects strings')\n    if old == '' then return text end\n    local out,pos = {},1\n    while true do\n        local first,last = text:find(old,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        out[#out+1] = new\n        pos = last + 1\n    end\n    return table.concat(out)\nend\nfunction R.utf8_len(text)\n    assert(type(text)=='string','utf8_len expects a string')\n    return #utf8chars(text)\nend\nfunction R.utf8_chars(text)\n    assert(type(text)=='string','utf8_chars expects a string')\n    local out = R.list()\n    for _,ch in ipairs(utf8chars(text)) do out[#out+1] = ch end\n    return out\nend\nfunction R.utf8_slice(text,first,last)\n    assert(type(text)=='string','utf8_slice expects a string')\n    local chars = utf8chars(text)\n    local i = first and tonumber(R.numberKey(first)) or 0\n    local j = last and tonumber(R.numberKey(last)) or #chars\n    assert(i >= 0 and j >= i and j <= #chars,'utf8_slice out of bounds')\n    local out = {}\n    for p=i+1,j do out[#out+1] = chars[p] end\n    return table.concat(out)\nend\n\n-- ---- Option and Result ----\nfunction R.is_some(v) return is_some(v) end\nfunction R.is_none(v) return v == R.None end\nfunction R.is_ok(v) return is_ok(v) end\nfunction R.is_err(v) return is_err(v) end\nfunction R.ok(v)\n    if is_ok(v) then return R.Some(v[1]) end\n    if is_err(v) then return R.None end\n    if v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.err(v)\n    if is_err(v) then return R.Some(v[1]) end\n    if is_ok(v) then return R.None end\n    error('expected Result')\nend\nfunction R.unwrap(v)\n    if present(v) then return v[1] end\n    if v == R.None then error('called unwrap on None') end\n    if is_err(v) then error('called unwrap on Err: '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.unwrap_err(v)\n    if is_err(v) then return v[1] end\n    if is_ok(v) then error('called unwrap_err on Ok: '..R.str(v[1])) end\n    error('expected Result')\nend\nfunction R.expect(v,text)\n    if present(v) then return v[1] end\n    local msg = message(text)\n    if v == R.None then error(msg..': None') end\n    if is_err(v) then error(msg..': '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.expect_err(v,text)\n    if is_err(v) then return v[1] end\n    local msg = message(text)\n    if is_ok(v) then error(msg..': Ok('..R.str(v[1])..')') end\n    error('expected Result')\nend\nfunction R.unwrap_or(v,fallback)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.unwrap_or_else(v,fn)\n    if present(v) then return v[1] end\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.map_err(v,fn)\n    if is_err(v) then return R.Err(fn(v[1])) end\n    if is_ok(v) or v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.and_then(v,fn)\n    if v == R.None or is_err(v) then return v end\n    if present(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.or_else(v,fn)\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    if present(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.option_or(v,fallback)\n    if present(v) then return v end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.ok_or(v,err)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(err) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.ok_or_else(v,fn)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(fn()) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.is_some_and(v,predicate)\n    if not is_some(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.is_ok_and(v,predicate)\n    if not is_ok(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.inspect(v,fn)\n    if present(v) then fn(v[1]) end\n    return v\nend\nfunction R.map_or(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.map_or_else(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None then return fallback() end\n    if is_err(v) then return fallback(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.flatten(v)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return v end\n    error('expected Option or Result')\nend\n\n-- ---- collections ----\nfunction R.flat_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        for nested in R.iter(fn(value)) do out[#out+1] = nested end\n    end\n    return out\nend\nfunction R.filter_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        local mapped = fn(value)\n        if is_some(mapped) then out[#out+1] = mapped[1] end\n    end\n    return out\nend\nfunction R.partition(items,predicate)\n    local yes,no = R.list(),R.list()\n    for value in R.iter(items) do\n        if predicate(value) then yes[#yes+1] = value else no[#no+1] = value end\n    end\n    return R.tuple(yes,no)\nend\nfunction R.group_by(items,keyfn)\n    local out = R.map('',{})\n    for value in R.iter(items) do\n        local key = keyfn(value)\n        local bucket = R.get(out,key)\n        if bucket == nil then bucket = R.list(); R.set(out,key,bucket) end\n        bucket[#bucket+1] = value\n    end\n    return out\nend\nfunction R.unique(items)\n    local out = R.list()\n    for value in R.iter(items) do\n        local exists = false\n        for _,seen in ipairs(out) do if R.eq(seen,value) then exists = true; break end end\n        if not exists then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.take(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'take count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then break end\n        out[#out+1] = value; i = i + 1\n    end\n    return out\nend\nfunction R.skip(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'skip count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then out[#out+1] = value end\n        i = i + 1\n    end\n    return out\nend\nfunction R.take_while(items,predicate)\n    local out = R.list()\n    for value in R.iter(items) do\n        if not predicate(value) then break end\n        out[#out+1] = value\n    end\n    return out\nend\nfunction R.skip_while(items,predicate)\n    local out, keeping = R.list(),false\n    for value in R.iter(items) do\n        if not keeping and not predicate(value) then keeping = true end\n        if keeping then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.min_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) < 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.max_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) > 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.sort_by(items,keyfn)\n    local out = R.collect(items)\n    local keyed = {}\n    for i,value in ipairs(out) do keyed[i] = {value=value, key=keyfn(value), index=i} end\n    table.sort(keyed,function(a,b)\n        local c = order(a.key,b.key)\n        if c ~= 0 then return c < 0 end\n        return a.index < b.index\n    end)\n    for i,item in ipairs(keyed) do out[i] = item.value end\n    return out\nend\nfunction R.index_of(items,value) return R.find(items,value) end\nfunction R.sum_by(items,fn)\n    local sum = 0\n    for value in R.iter(items) do sum = R.arith('+',sum,fn(value)) end\n    return sum\nend\n\n-- ---- maps ----\nfunction R.entries(m)\n    assert(type(m)=='table' and m.entries,'entries expects a Map')\n    local out = R.list()\n    for tuple in R.iter(m) do out[#out+1] = tuple end\n    return out\nend\nfunction R.has_key(m,key)\n    assert(type(m)=='table' and m.entries,'has_key expects a Map')\n    return R.get(m,key) ~= nil\nend\nfunction R.get_or(m,key,fallback)\n    local value = R.get(m,key)\n    if value == nil then return fallback end\n    return value\nend\nfunction R.merge(a,b)\n    assert(type(a)=='table' and a.entries and type(b)=='table' and b.entries,'merge expects Maps')\n    local name = a.kind == 'Map' and '' or a.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(a.order) do R.set(out,e.key,e.value) end\n    for _,e in ipairs(b.order) do R.set(out,e.key,e.value) end\n    return out\nend\nfunction R.map_values(m,fn)\n    assert(type(m)=='table' and m.entries,'map_values expects a Map')\n    local name = m.kind == 'Map' and '' or m.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(m.order) do R.set(out,e.key,fn(e.value)) end\n    return out\nend\nfunction R.put(m,key,value)\n    assert(type(m)=='table' and m.entries,'put expects a Map')\n    R.set(m,key,value)\n    return m\nend\nfunction R.update(m,key,fn)\n    assert(type(m)=='table' and m.entries,'update expects a Map')\n    local current = R.get(m,key)\n    if current == nil then return m end\n    R.set(m,key,fn(current))\n    return m\nend\n\n-- ---- files, environment and paths ----\nlocal function io_available() return type(io)=='table' and io.open ~= nil end\nfunction R.cli_args()\n    local out = R.list()\n    if type(arg) ~= 'table' then return out end\n    local n = 0\n    for k in pairs(arg) do if type(k)=='number' and k > n then n = k end end\n    for i=1,n do out[#out+1] = tostring(arg[i]) end\n    return out\nend\nfunction R.env(name)\n    assert(type(name)=='string','env expects a variable name')\n    local ok,value = pcall(function() return os.getenv(name) end)\n    if not ok or value == nil then return R.None end\n    return R.Some(value)\nend\nfunction R.read_file(path)\n    assert(type(path)=='string','read_file expects a path')\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'rb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local data = f:read('*a')\n    f:close()\n    if data == nil then return R.Err('cannot read file') end\n    return R.Ok(data)\nend\nfunction R.write_file(path,data)\n    assert(type(path)=='string','write_file expects a path')\n    if type(data) ~= 'string' then data = R.str(data) end\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'wb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local ok,writeErr = f:write(data)\n    f:close()\n    if not ok then return R.Err(writeErr or 'cannot write file') end\n    return R.Ok(true)\nend\nfunction R.read_stdin()\n    if type(io) ~= 'table' or io.read == nil then return R.Err('io library unavailable') end\n    local data = io.read('*a')\n    if data == nil then return R.Err('cannot read stdin') end\n    return R.Ok(data)\nend\nfunction R.exit(code)\n    local n = code and tonumber(R.numberKey(code)) or 0\n    if os and os.exit then os.exit(n) end\n    return R.None\nend\nfunction R.path_join(a,b)\n    assert(type(a)=='string' and type(b)=='string','path_join expects strings')\n    if b:sub(1,1) == '/' or a == '' then return b end\n    if b == '' then return a end\n    if a:sub(-1) == '/' then return a..b end\n    return a..'/'..b\nend\nfunction R.path_dirname(path)\n    assert(type(path)=='string','path_dirname expects a string')\n    local trimmed = path:gsub('/+$','')\n    local i = trimmed:match('^.*()/')\n    if not i then return '.' end\n    if i == 1 then return '/' end\n    return trimmed:sub(1,i-1)\nend\nfunction R.path_basename(path)\n    assert(type(path)=='string','path_basename expects a string')\n    local trimmed = path:gsub('/+$','')\n    return trimmed:match('([^/]*)$') or ''\nend\nfunction R.path_ext(path)\n    assert(type(path)=='string','path_ext expects a string')\n    local base = path:match('([^/]*)$') or ''\n    local dot = base:match('()%.')\n    while dot do\n        local nextDot = base:match('()%.',dot+1)\n        if not nextDot then break end\n        dot = nextDot\n    end\n    if not dot or dot == 1 then return '' end\n    return base:sub(dot)\nend\nlocal function shell_quote(s)\n    return \"'\" .. tostring(s):gsub(\"'\", \"'\\\\''\") .. \"'\"\nend\nlocal function shell_ok(cmd)\n    local ok = os.execute(cmd)\n    return ok == true or ok == 0\nend\nfunction R.cwd()\n    local ok, value = pcall(function() return os.getenv('PWD') end)\n    if ok and type(value) == 'string' and value ~= '' then return value end\n    return '.'\nend\nfunction R.path_exists(path)\n    assert(type(path)=='string','path_exists expects a string')\n    local f = io.open(path,'rb')\n    if f then f:close(); return true end\n    return shell_ok('test -e ' .. shell_quote(path))\nend\nfunction R.make_dir(path)\n    assert(type(path)=='string','make_dir expects a string')\n    if path == '' then return false end\n    return shell_ok('mkdir -p -- ' .. shell_quote(path))\nend\nfunction R.remove_tree(path)\n    assert(type(path)=='string','remove_tree expects a string')\n    if path == '' or path == '/' then return false end\n    return shell_ok('rm -rf -- ' .. shell_quote(path))\nend\nfunction R.list_dir(path)\n    assert(type(path)=='string','list_dir expects a string')\n    local out = R.list()\n    local p = io.popen('find ' .. shell_quote(path) .. \" -mindepth 1 -maxdepth 1 -printf '%f\\\\n' 2>/dev/null\")\n    if not p then return out end\n    local names = {}\n    for line in p:lines() do names[#names+1] = line end\n    p:close()\n    table.sort(names)\n    for i=1,#names do out[i] = names[i] end\n    return out\nend\nfunction R.copy_file(src,dst)\n    assert(type(src)=='string' and type(dst)=='string','copy_file expects paths')\n    local input = io.open(src,'rb')\n    if not input then return R.Err('cannot open ' .. src) end\n    local data = input:read('*a')\n    input:close()\n    return R.write_file(dst, data)\nend\nfunction R.shell_quote(s)\n    return \"'\" .. tostring(s):gsub(\"'\", \"'\\\\''\") .. \"'\"\nend\nfunction R.run_command(cmd)\n    assert(type(cmd)=='string','run_command expects a string')\n    local marker = '__SIMP_RC__'\n    local p = io.popen('(' .. cmd .. ') 2>&1; printf \"\\\\n' .. marker .. '%s\\\\n\" \"$?\"')\n    if not p then return R.list(-1, '') end\n    local lines = {}\n    for line in p:lines() do lines[#lines+1] = line end\n    p:close()\n    local text = table.concat(lines, '\\n')\n    local idx = text:match('()\\n' .. marker .. '%d+\\n?$')\n    if not idx then return R.list(-1, text) end\n    local rc = tonumber(text:sub(idx + 1 + #marker):match('^(%d+)'))\n    return R.list(rc or -1, text:sub(1, idx - 1))\nend\nfunction R.sha256(text, raw)\n    assert(type(text) == 'string', 'sha256 expects a string')\n    local U = 4294967296\n    local function u32(x) return x % U end\n    local bitlib = rawget(_G, 'bit')\n    if not bitlib then\n        local ok, m = pcall(require, 'bit')\n        if ok then bitlib = m end\n    end\n    if not bitlib then bitlib = rawget(_G, 'bit32') end\n    local band, bor, bxor, bnot, rrot\n    if bitlib and bitlib.band then\n        band = function(a,b) return u32(bitlib.band(a,b)) end\n        bor = function(a,b) return u32(bitlib.bor(a,b)) end\n        bxor = function(a,b) return u32(bitlib.bxor(a,b)) end\n        bnot = function(a) return u32(bitlib.bnot(a)) end\n        if bitlib.ror then\n            rrot = function(x,n) return u32(bitlib.ror(x,n)) end\n        elseif bitlib.rrotate then\n            rrot = function(x,n) return u32(bitlib.rrotate(x,n)) end\n        else\n            local rshift, lshift = bitlib.rshift, bitlib.lshift\n            rrot = function(x,n)\n                n = n % 32\n                if n == 0 then return u32(x) end\n                return u32(bor(u32(rshift(x,n)), u32(lshift(x, 32 - n))))\n            end\n        end\n    else\n        band = function(a,b)\n            a, b = u32(a), u32(b)\n            local res, p = 0, 1\n            for _ = 1, 32 do\n                local aa, bb = a % 2, b % 2\n                if aa == 1 and bb == 1 then res = res + p end\n                a, b, p = (a - aa) / 2, (b - bb) / 2, p * 2\n            end\n            return res\n        end\n        bor = function(a,b)\n            a, b = u32(a), u32(b)\n            local res, p = 0, 1\n            for _ = 1, 32 do\n                local aa, bb = a % 2, b % 2\n                if aa == 1 or bb == 1 then res = res + p end\n                a, b, p = (a - aa) / 2, (b - bb) / 2, p * 2\n            end\n            return res\n        end\n        bxor = function(a,b)\n            a, b = u32(a), u32(b)\n            local res, p = 0, 1\n            for _ = 1, 32 do\n                local aa, bb = a % 2, b % 2\n                if aa ~= bb then res = res + p end\n                a, b, p = (a - aa) / 2, (b - bb) / 2, p * 2\n            end\n            return res\n        end\n        bnot = function(a) return U - 1 - u32(a) end\n        local function rshift(a,n) n = n % 32; return math.floor(u32(a) / 2^n) end\n        local function lshift(a,n) n = n % 32; return u32(u32(a) * 2^n) end\n        rrot = function(x,n)\n            n = n % 32\n            if n == 0 then return u32(x) end\n            return u32(rshift(x,n) + lshift(x, 32 - n))\n        end\n    end\n    local K = {\n        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,\n        0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,\n        0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,\n        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,\n        0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,\n        0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,\n        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,\n        0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,\n    }\n    local H = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19}\n    local msg = text\n    local bits = #msg * 8\n    msg = msg .. string.char(128)\n    local pad = (56 - (#msg % 64)) % 64\n    if pad > 0 then msg = msg .. string.rep(string.char(0), pad) end\n    local hi, lo = math.floor(bits / U), bits % U\n    for shift = 24, 0, -8 do msg = msg .. string.char(math.floor(hi / (2^shift)) % 256) end\n    for shift = 24, 0, -8 do msg = msg .. string.char(math.floor(lo / (2^shift)) % 256) end\n    local w = {}\n    for pos = 1, #msg, 64 do\n        local chunk = msg:sub(pos, pos + 63)\n        for i = 1, 16 do\n            local b1, b2, b3, b4 = chunk:byte((i-1)*4+1, (i-1)*4+4)\n            w[i] = ((b1*256 + b2)*256 + b3)*256 + b4\n        end\n        for i = 17, 64 do\n            local x, y = w[i-15], w[i-2]\n            local s0 = bxor(bxor(rrot(x,7), rrot(x,18)), math.floor(x / 8))\n            local s1 = bxor(bxor(rrot(y,17), rrot(y,19)), math.floor(y / 1024))\n            w[i] = (w[i-16] + s0 + w[i-7] + s1) % U\n        end\n        local a,b,c,d,e,f,g,h = H[1],H[2],H[3],H[4],H[5],H[6],H[7],H[8]\n        for i = 1, 64 do\n            local S1 = bxor(bxor(rrot(e,6), rrot(e,11)), rrot(e,25))\n            local ch = bxor(band(e,f), band(bnot(e),g))\n            local temp1 = (h + S1 + ch + K[i] + w[i]) % U\n            local S0 = bxor(bxor(rrot(a,2), rrot(a,13)), rrot(a,22))\n            local maj = bxor(bxor(band(a,b), band(a,c)), band(b,c))\n            local temp2 = (S0 + maj) % U\n            h, g, f, e = g, f, e, (d + temp1) % U\n            d, c, b, a = c, b, a, (temp1 + temp2) % U\n        end\n        H[1] = (H[1] + a) % U; H[2] = (H[2] + b) % U; H[3] = (H[3] + c) % U; H[4] = (H[4] + d) % U\n        H[5] = (H[5] + e) % U; H[6] = (H[6] + f) % U; H[7] = (H[7] + g) % U; H[8] = (H[8] + h) % U\n    end\n    if raw then\n        local bytes = {}\n        for i = 1, 8 do\n            local v = H[i]\n            bytes[i] = string.char(math.floor(v / 16777216) % 256, math.floor(v / 65536) % 256, math.floor(v / 256) % 256, v % 256)\n        end\n        return table.concat(bytes)\n    end\n    local out = {}\n    for i = 1, 8 do out[i] = string.format('%08x', H[i]) end\n    return table.concat(out)\nend\nend\n\n\ndo\nlocal unpack = table.unpack or unpack\nlocal function wrap(lib,name)\n    return function(...)\n        local fn=assert(lib and lib[name], 'Lua library function unavailable: '..name)\n        local args = {...}\n        for i=1,#args do\n            local v=args[i]\n            if type(v)=='table' and R.numeric(v) then\n                args[i]=tonumber(R.numberKey(v))\n            end\n        end\n        local result = fn(unpack(args))\n        if result == nil then return R.None end\n        return result\n    end\nend\nR.Lua = {__module=true}\nR.Lua.string={__module=true}\nR.Lua.string.len=wrap(string,\"len\")\nR.Lua.string.lower=wrap(string,\"lower\")\nR.Lua.string.upper=wrap(string,\"upper\")\nR.Lua.string.reverse=wrap(string,\"reverse\")\nR.Lua.string.sub=wrap(string,\"sub\")\nR.Lua.string.rep=wrap(string,\"rep\")\nR.Lua.string.char=wrap(string,\"char\")\nR.Lua.string.format=wrap(string,\"format\")\nR.Lua.string.find=wrap(string,\"find\")\nR.Lua.string.match=wrap(string,\"match\")\nR.Lua.string.gmatch=wrap(string,\"gmatch\")\nR.Lua.string.gsub=wrap(string,\"gsub\")\nR.Lua.string.byte=wrap(string,\"byte\")\nR.Lua.math={__module=true}\nR.Lua.math.abs=wrap(math,\"abs\")\nR.Lua.math.ceil=wrap(math,\"ceil\")\nR.Lua.math.floor=wrap(math,\"floor\")\nR.Lua.math.sqrt=wrap(math,\"sqrt\")\nR.Lua.math.exp=wrap(math,\"exp\")\nR.Lua.math.log=wrap(math,\"log\")\nR.Lua.math.sin=wrap(math,\"sin\")\nR.Lua.math.cos=wrap(math,\"cos\")\nR.Lua.math.tan=wrap(math,\"tan\")\nR.Lua.math.rad=wrap(math,\"rad\")\nR.Lua.math.deg=wrap(math,\"deg\")\nR.Lua.math.min=wrap(math,\"min\")\nR.Lua.math.max=wrap(math,\"max\")\nR.Lua.math.fmod=wrap(math,\"fmod\")\nR.Lua.math.modf=function(x) local a,c=math.modf(tonumber(R.numberKey(x)) or x); return R.tuple(a,c) end\nR.Lua.math.random=wrap(math,\"random\")\nR.Lua.math.randomseed=wrap(math,\"randomseed\")\nR.Lua.table={__module=true}\nR.Lua.table.concat=wrap(table,\"concat\")\nR.Lua.table.insert=wrap(table,\"insert\")\nR.Lua.table.remove=wrap(table,\"remove\")\nR.Lua.table.sort=wrap(table,\"sort\")\nR.Lua.table.pack=wrap(table,\"pack\")\nR.Lua.os={__module=true}\nR.Lua.os.clock=wrap(os,\"clock\")\nR.Lua.os.time=wrap(os,\"time\")\nR.Lua.os.date=wrap(os,\"date\")\nend\n\n\ndo\n-- R.typed asserts on mismatch and can return false on success.\nfunction R.patternTyped(v,t,G)\n    local ok = pcall(R.typed,v,t,G)\n    return ok\nend\nfunction R.patternShape(v,tag)\n    return not v.entries and (v.tag==true)==tag\nend\nfunction R.patternMap(v,name)\n    return type(v)=='table' and v.entries~=nil and (name=='' or R.is(v,name))\nend\nfunction R.patternList(v,n)\n    return R.is(v,'List') and R.len(v)>=n\nend\nfunction R.patternPrefix(v,p)\n    return type(v)=='string' and v:sub(1,#p)==p\nend\nfunction R.patternAfter(v,p)\n    return v:sub(#p+1)\nend\nfunction R.patternArgs(a,k,names,rest,kw)\n    if not rest and #a>#names then return false end\n    local used={}\n    local count=0\n    for i,name in ipairs(names) do\n        if i<=#a then\n            if name and R.get(k,name)~=nil then return false end\n        else\n            if not name or used[name] or R.get(k,name)==nil then return false end\n            used[name]=true\n            count=count+1\n        end\n    end\n    return kw or count==R.len(k)\nend\nfunction R.patternArg(a,k,i,name)\n    if i<#a then return R.get(a,i) end\n    return R.get(k,name)\nend\nfunction R.patternRest(a,n)\n    local t=R.list()\n    for i=n+1,#a do t[#t+1]=a[i] end\n    return t\nend\nfunction R.patternKeys(k,names)\n    local used,t={},R.map('',{})\n    for _,name in ipairs(names) do if name then used[name]=true end end\n    for _,e in ipairs(k.order) do\n        if not used[e.key] then R.set(t,e.key,e.value) end\n    end\n    return t\nend\nend\n\nlocal P = {}\nP[\"filter\"] = R.fn(\"filter\",assert(R[\"filter\"]),\"Keep the elements for which predicate returns true. Returns a new list in encounter order and leaves the input unchanged.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2, 3].filter(|n|{n > 1})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 3]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"map\"] = R.fn(\"map\",assert(R[\"transform\"]),\"Apply transform to each element and return the results in a new list.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2].map(|n|{n * 2})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 4]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"transform\"] = R.fn(\"transform\",assert(R[\"transform\"]),\"Apply a function to each element and collect the results in order.\")\nP[\"size\"] = R.fn(\"size\",assert(R[\"size\"]),\"Count the elements in a collection, entries in a map, or bytes in a string.\")\nP[\"len\"] = R.fn(\"len\",assert(R[\"len\"]),\"Return the number of elements, map entries, or string bytes.\")\nP[\"empty\"] = R.fn(\"empty\",assert(R[\"empty\"]),\"Return true if the collection has no elements.\")\nP[\"all\"] = R.fn(\"all\",assert(R[\"all\"]),\"Return true if every element satisfies predicate. An empty input returns true.\")\nP[\"any\"] = R.fn(\"any\",assert(R[\"any\"]),\"Return true as soon as an element satisfies predicate. An empty input returns false.\")\nP[\"for_each\"] = R.fn(\"for_each\",assert(R[\"for_each\"]),\"Call action once for each element in iteration order.\")\nP[\"sum\"] = R.fn(\"sum\",assert(R[\"sum\"]),\"Add all elements, starting from zero.\")\nP[\"reduce\"] = R.fn(\"reduce\",assert(R[\"reduce\"]),\"Combine elements from left to right. Without an initial value the first element becomes the accumulator.\")\nP[\"fold\"] = R.fn(\"fold\",assert(R[\"fold\"]),\"Start with initial and call combine(accumulator, element) for each element.\")\nP[\"collect\"] = R.fn(\"collect\",assert(R[\"collect\"]),\"Copy an iterable into a new list, consuming an iterator if supplied.\")\nP[\"enumerate\"] = R.fn(\"enumerate\",assert(R[\"enumerate\"]),\"Yield (index, element) pairs. The first index defaults to zero.\")\nP[\"range\"] = R.fn(\"range\",assert(R[\"range\"]),\"Yield numbers up to but excluding stop. Start defaults to zero and step to one. The step must be nonzero.\")\nP[\"zip\"] = R.fn(\"zip\",assert(R[\"zip\"]),\"Pair corresponding elements in order, stopping at the shorter input.\")\nP[\"keys\"] = R.fn(\"keys\",assert(R[\"keys\"]),\"Return the keys in insertion order.\")\nP[\"values\"] = R.fn(\"values\",assert(R[\"values\"]),\"Return the values in key insertion order.\")\nP[\"at\"] = R.fn(\"at\",assert(R[\"at\"]),\"Return the element at a zero-based index. An invalid index raises an error.\")\nP[\"front\"] = R.fn(\"front\",assert(R[\"front\"]),\"Return the first element. An empty list raises an error.\")\nP[\"back\"] = R.fn(\"back\",assert(R[\"back\"]),\"Return the last element. An empty list raises an error.\")\nP[\"capacity\"] = R.fn(\"capacity\",assert(R[\"capacity\"]),\"Return the logical capacity, which is at least the current size.\")\nP[\"reserve\"] = R.fn(\"reserve\",assert(R[\"reserve\"]),\"Raise the logical capacity to at least count without changing the size.\")\nP[\"shrink_to_fit\"] = R.fn(\"shrink_to_fit\",assert(R[\"shrink_to_fit\"]),\"Set the logical capacity to the current size and return the same list.\")\nP[\"insert\"] = R.fn(\"insert\",assert(R[\"insert\"]),\"Insert value before the zero-based index and return the modified list.\")\nP[\"push_back\"] = R.fn(\"push_back\",assert(R[\"push_back\"]),\"Append value in place and return the same list.\")\nP[\"push_front\"] = R.fn(\"push_front\",assert(R[\"push_front\"]),\"Insert value at the beginning and return the modified list.\")\nP[\"push\"] = R.fn(\"push\",assert(R[\"push_back\"]),\"Append value in place. Alias for push_back.\")\nP[\"append\"] = R.fn(\"append\",assert(R[\"push_back\"]),\"Append one value and return the modified list.\")\nP[\"emplace_back\"] = R.fn(\"emplace_back\",assert(R[\"push_back\"]),\"Append one value in place. Alias for push_back.\")\nP[\"remove\"] = R.fn(\"remove\",assert(R[\"remove\"]),\"Remove and return the element at a zero-based index.\")\nP[\"pop_back\"] = R.fn(\"pop_back\",assert(R[\"pop_back\"]),\"Remove and return the last element. An empty list raises an error.\")\nP[\"pop_front\"] = R.fn(\"pop_front\",assert(R[\"pop_front\"]),\"Remove and return the first element. An empty list raises an error.\")\nP[\"pop\"] = R.fn(\"pop\",assert(R[\"pop_back\"]),\"Remove and return the last element. Alias for pop_back.\")\nP[\"erase\"] = R.fn(\"erase\",assert(R[\"erase\"]),\"Remove a key or index, or erase the half-open interval [start, stop) in place.\")\nP[\"clear\"] = R.fn(\"clear\",assert(R[\"clear\"]),\"Remove all elements or entries and return the same collection.\")\nP[\"resize\"] = R.fn(\"resize\",assert(R[\"resize\"]),\"Change the list size in place. New positions hold fill, defaulting to None.\")\nP[\"extend\"] = R.fn(\"extend\",assert(R[\"extend\"]),\"Append every element of other and return the modified list.\")\nP[\"assign\"] = R.fn(\"assign\",assert(R[\"listAssign\"]),\"Replace the contents with elements from another iterable or count copies of value.\")\nP[\"slice\"] = R.fn(\"slice\",assert(R[\"slice\"]),\"Copy elements from start inclusive to stop exclusive. Omitted bounds default to zero and the list size.\")\nP[\"swap\"] = R.fn(\"swap\",assert(R[\"swap\"]),\"Exchange the contents of two lists or swap two indexed elements in place.\")\nP[\"reverse\"] = R.fn(\"reverse\",assert(R[\"reverse\"]),\"Reverse the list in place and return it.\")\nP[\"sort\"] = R.fn(\"sort\",assert(R[\"sort\"]),\"Sort the list in place. An optional comparator returns true when its first argument belongs before its second.\")\nP[\"sorted\"] = R.fn(\"sorted\",assert(R[\"sorted\"]),\"Return a sorted copy without changing the input. The optional comparator must not block.\")\nP[\"find_if\"] = R.fn(\"find_if\",assert(R[\"find_if\"]),\"Return the zero-based index of the first matching element, or -1 if none matches.\")\nP[\"find\"] = R.fn(\"find\",assert(R[\"find\"]),\"Return the first zero-based index of value, or -1 if absent.\")\nP[\"contains\"] = R.fn(\"contains\",assert(R[\"contains\"]),\"Test whether the collection contains value. For maps this tests key membership.\")\nP[\"count\"] = R.fn(\"count\",assert(R[\"count\"]),\"Count the elements equal to value.\")\nP[\"split\"] = R.fn(\"split\",assert(R[\"split\"]),\"Split text by a literal separator. An empty separator splits into UTF-8 characters.\")\nP[\"join\"] = R.fn(\"join\",assert(R[\"join\"]),\"Join values with a separator. With one task argument, wait for the spawned task.\")\nP[\"lower\"] = R.fn(\"lower\",assert(R[\"lower\"]),\"Convert ASCII letters to lowercase.\")\nP[\"upper\"] = R.fn(\"upper\",assert(R[\"upper\"]),\"Convert ASCII letters to uppercase.\")\nP[\"trim\"] = R.fn(\"trim\",assert(R[\"trim\"]),\"Remove leading and trailing whitespace.\")\nP[\"trim_start\"] = R.fn(\"trim_start\",assert(R[\"trim_start\"]),\"Remove leading whitespace.\")\nP[\"trim_end\"] = R.fn(\"trim_end\",assert(R[\"trim_end\"]),\"Remove trailing whitespace.\")\nP[\"starts_with\"] = R.fn(\"starts_with\",assert(R[\"starts_with\"]),\"Return true when text starts with prefix.\")\nP[\"ends_with\"] = R.fn(\"ends_with\",assert(R[\"ends_with\"]),\"Return true when text ends with suffix.\")\nP[\"replace\"] = R.fn(\"replace\",assert(R[\"replace\"]),\"Replace every plain occurrence of old with new.\")\nP[\"utf8_len\"] = R.fn(\"utf8_len\",assert(R[\"utf8_len\"]),\"Count Unicode code points in text.\")\nP[\"utf8_chars\"] = R.fn(\"utf8_chars\",assert(R[\"utf8_chars\"]),\"Split text into single UTF-8 characters.\")\nP[\"utf8_slice\"] = R.fn(\"utf8_slice\",assert(R[\"utf8_slice\"]),\"Extract a zero-based half-open slice by Unicode code points.\")\nP[\"is_some\"] = R.fn(\"is_some\",assert(R[\"is_some\"]),\"Return true when value is Some.\")\nP[\"is_none\"] = R.fn(\"is_none\",assert(R[\"is_none\"]),\"Return true when value is None.\")\nP[\"is_ok\"] = R.fn(\"is_ok\",assert(R[\"is_ok\"]),\"Return true when value is Ok.\")\nP[\"is_err\"] = R.fn(\"is_err\",assert(R[\"is_err\"]),\"Return true when value is Err.\")\nP[\"ok\"] = R.fn(\"ok\",assert(R[\"ok\"]),\"Convert a Result to Option: Ok(x) becomes Some(x), Err becomes None.\")\nP[\"err\"] = R.fn(\"err\",assert(R[\"err\"]),\"Convert a Result to Option: Err(e) becomes Some(e), Ok becomes None.\")\nP[\"unwrap\"] = R.fn(\"unwrap\",assert(R[\"unwrap\"]),\"Unwrap Ok or Some, raising an error for Err or None.\")\nP[\"unwrap_err\"] = R.fn(\"unwrap_err\",assert(R[\"unwrap_err\"]),\"Unwrap the error of Err, raising an error for Ok.\")\nP[\"expect\"] = R.fn(\"expect\",assert(R[\"expect\"]),\"Unwrap Ok or Some, raising message with the failing value otherwise.\")\nP[\"expect_err\"] = R.fn(\"expect_err\",assert(R[\"expect_err\"]),\"Unwrap Err, raising message with Ok otherwise.\")\nP[\"unwrap_or\"] = R.fn(\"unwrap_or\",assert(R[\"unwrap_or\"]),\"Return the contained value, or fallback for Err and None.\")\nP[\"unwrap_or_else\"] = R.fn(\"unwrap_or_else\",assert(R[\"unwrap_or_else\"]),\"Return the contained value, or call fallback lazily for Err or None.\")\nP[\"map_err\"] = R.fn(\"map_err\",assert(R[\"map_err\"]),\"Transform an Err value, leaving Ok and Option values unchanged.\")\nP[\"and_then\"] = R.fn(\"and_then\",assert(R[\"and_then\"]),\"Chain Option or Result computations without nested matching.\")\nP[\"or_else\"] = R.fn(\"or_else\",assert(R[\"or_else\"]),\"Return the value when present, otherwise call a fallback producing a value.\")\nP[\"or\"] = R.fn(\"or\",assert(R[\"option_or\"]),\"Return the value when present, otherwise return the fallback value.\")\nP[\"ok_or\"] = R.fn(\"ok_or\",assert(R[\"ok_or\"]),\"Convert None to Err(err) and Some(x) to Ok(x).\")\nP[\"ok_or_else\"] = R.fn(\"ok_or_else\",assert(R[\"ok_or_else\"]),\"Convert None to Err(fallback()) and Some(x) to Ok(x).\")\nP[\"is_some_and\"] = R.fn(\"is_some_and\",assert(R[\"is_some_and\"]),\"Return true when Some exists and satisfies predicate.\")\nP[\"is_ok_and\"] = R.fn(\"is_ok_and\",assert(R[\"is_ok_and\"]),\"Return true when Ok exists and satisfies predicate.\")\nP[\"inspect\"] = R.fn(\"inspect\",assert(R[\"inspect\"]),\"Call action on the contained value when present and return the original value.\")\nP[\"map_or\"] = R.fn(\"map_or\",assert(R[\"map_or\"]),\"Map or return a default value when Err or None.\")\nP[\"map_or_else\"] = R.fn(\"map_or_else\",assert(R[\"map_or_else\"]),\"Map or call a lazy default function when Err or None.\")\nP[\"flatten\"] = R.fn(\"flatten\",assert(R[\"flatten\"]),\"Flatten a nested Option or Result by one level.\")\nP[\"flat_map\"] = R.fn(\"flat_map\",assert(R[\"flat_map\"]),\"Map each element to an iterable and concatenate the results.\")\nP[\"filter_map\"] = R.fn(\"filter_map\",assert(R[\"filter_map\"]),\"Map elements and keep only Some results.\")\nP[\"partition\"] = R.fn(\"partition\",assert(R[\"partition\"]),\"Split elements into a tuple of passing and failing lists.\")\nP[\"group_by\"] = R.fn(\"group_by\",assert(R[\"group_by\"]),\"Group elements into a Map keyed by the result of key.\")\nP[\"unique\"] = R.fn(\"unique\",assert(R[\"unique\"]),\"Remove duplicate elements while preserving first occurrence order.\")\nP[\"take\"] = R.fn(\"take\",assert(R[\"take\"]),\"Return at most count elements from the front.\")\nP[\"skip\"] = R.fn(\"skip\",assert(R[\"skip\"]),\"Return elements after skipping the first count.\")\nP[\"take_while\"] = R.fn(\"take_while\",assert(R[\"take_while\"]),\"Take elements while predicate is true.\")\nP[\"skip_while\"] = R.fn(\"skip_while\",assert(R[\"skip_while\"]),\"Skip elements while predicate is true, then keep the rest.\")\nP[\"min_by\"] = R.fn(\"min_by\",assert(R[\"min_by\"]),\"Return Some(element) with the smallest key, or None when empty.\")\nP[\"max_by\"] = R.fn(\"max_by\",assert(R[\"max_by\"]),\"Return Some(element) with the largest key, or None when empty.\")\nP[\"sort_by\"] = R.fn(\"sort_by\",assert(R[\"sort_by\"]),\"Return a copy sorted by the key returned from keyfn.\")\nP[\"index_of\"] = R.fn(\"index_of\",assert(R[\"index_of\"]),\"Return the zero-based index of value, or -1 when absent.\")\nP[\"sum_by\"] = R.fn(\"sum_by\",assert(R[\"sum_by\"]),\"Sum values produced by fn for every element.\")\nP[\"entries\"] = R.fn(\"entries\",assert(R[\"entries\"]),\"Return key-value pairs in insertion order.\")\nP[\"has_key\"] = R.fn(\"has_key\",assert(R[\"has_key\"]),\"Return true when key exists in the map.\")\nP[\"get_or\"] = R.fn(\"get_or\",assert(R[\"get_or\"]),\"Return the value for key, or fallback when the key is absent.\")\nP[\"merge\"] = R.fn(\"merge\",assert(R[\"merge\"]),\"Return a new map containing entries of left and right; right wins on duplicates.\")\nP[\"map_values\"] = R.fn(\"map_values\",assert(R[\"map_values\"]),\"Return a new map with transform applied to each entry value.\")\nP[\"put\"] = R.fn(\"put\",assert(R[\"put\"]),\"Set a key in place and return the map.\")\nP[\"update\"] = R.fn(\"update\",assert(R[\"update\"]),\"Replace an existing value with transform(value) and return the map.\")\nP[\"abs\"] = R.fn(\"abs\",assert(R[\"abs\"]),\"Return the absolute value.\")\nP[\"min\"] = R.fn(\"min\",assert(R[\"min\"]),\"Return the smaller of two numbers.\")\nP[\"max\"] = R.fn(\"max\",assert(R[\"max\"]),\"Return the larger of two numbers.\")\nP[\"clamp\"] = R.fn(\"clamp\",assert(R[\"clamp\"]),\"Clamp x into the inclusive range [low, high].\")\nP[\"floor\"] = R.fn(\"floor\",assert(R[\"floor\"]),\"Round down to an integer.\")\nP[\"ceil\"] = R.fn(\"ceil\",assert(R[\"ceil\"]),\"Round up to an integer.\")\nP[\"round\"] = R.fn(\"round\",assert(R[\"round\"]),\"Round to the nearest integer, halves away from zero.\")\nP[\"gcd\"] = R.fn(\"gcd\",assert(R[\"gcd\"]),\"Return the greatest common divisor of two integers.\")\nP[\"divmod\"] = R.fn(\"divmod\",assert(R[\"divmod\"]),\"Return the integer quotient and remainder as a tuple.\")\nP[\"parse_int\"] = R.fn(\"parse_int\",assert(R[\"parse_int\"]),\"Parse a decimal integer, returning None when invalid.\")\nP[\"parse_decimal\"] = R.fn(\"parse_decimal\",assert(R[\"parse_decimal\"]),\"Parse a decimal number, returning None when invalid.\")\nP[\"sqrt\"] = R.fn(\"sqrt\",assert(R[\"sqrt\"]),\"Return the square root with high-precision decimal iteration.\")\nP[\"pow\"] = R.fn(\"pow\",assert(R[\"pow\"]),\"Raise x to an integer power.\")\nP[\"random\"] = R.fn(\"random\",assert(R[\"random\"]),\"Return a random decimal in [0, 1).\")\nP[\"random_int\"] = R.fn(\"random_int\",assert(R[\"random_int\"]),\"Return a random integer in [low, high].\")\nP[\"random_seed\"] = R.fn(\"random_seed\",assert(R[\"random_seed\"]),\"Seed the pseudo-random generator.\")\nP[\"cli_args\"] = R.fn(\"cli_args\",assert(R[\"cli_args\"]),\"Return command line arguments as a list of strings.\")\nP[\"env\"] = R.fn(\"env\",assert(R[\"env\"]),\"Read an environment variable as Option'Str.\")\nP[\"read_file\"] = R.fn(\"read_file\",assert(R[\"read_file\"]),\"Read a whole file as Result'Str'Str.\")\nP[\"write_file\"] = R.fn(\"write_file\",assert(R[\"write_file\"]),\"Write text to a file, returning Ok(true) or Err(message).\")\nP[\"read_stdin\"] = R.fn(\"read_stdin\",assert(R[\"read_stdin\"]),\"Read all of standard input as Result'Str'Str.\")\nP[\"exit\"] = R.fn(\"exit\",assert(R[\"exit\"]),\"Exit the process with an integer status code.\")\nP[\"path_join\"] = R.fn(\"path_join\",assert(R[\"path_join\"]),\"Join two path segments.\")\nP[\"path_dirname\"] = R.fn(\"path_dirname\",assert(R[\"path_dirname\"]),\"Return the directory portion of a path.\")\nP[\"path_basename\"] = R.fn(\"path_basename\",assert(R[\"path_basename\"]),\"Return the final component of a path.\")\nP[\"path_ext\"] = R.fn(\"path_ext\",assert(R[\"path_ext\"]),\"Return the final extension including the dot, or an empty string.\")\n\n\n") end

end
return R.None
end end
error("no matching clause for runtime_bundle") end)
v1556["runtime_bundle"] = v1557
end
local v1558 = {__module=true}
do
local v1559
local v1560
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
v1559 = R.fn("proj_starts_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v1629 = R.patternArg(A,K,0,"s")
local v1630 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v1629),R.call(P["len"],v1630)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1629,R.num("1"),R.call(P["len"],v1630)),v1630)) end

end
return R.None
end end
error("no matching clause for proj_starts_with") end)
v1558["proj_starts_with"] = v1559
v1560 = R.fn("proj_name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v1631 = R.patternArg(A,K,0,"items")
local v1632 = R.patternArg(A,K,1,"want")

do
for v1633 in R.iter(v1631) do
if true then
local v1634 = v1633

if R.bin("==",v1634,v1632) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for proj_name_in_list") end)
v1558["proj_name_in_list"] = v1560
v1561 = R.fn("proj_trim",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1635 = R.patternArg(A,K,0,"s")

do
local v1636 = R.num("1")
local v1637 = R.call(P["len"],v1635)
while (R.bin("<=",v1636,v1637) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1635,v1636),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1635,v1636),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1635,v1636),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1635,v1636),R.num("10")))) do
v1636 = R.assign(v1636,R.bin("+",v1636,R.num("1")))
end
while (R.bin(">=",v1637,v1636) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1635,v1637),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1635,v1637),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1635,v1637),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1635,v1637),R.num("10")))) do
v1637 = R.assign(v1637,R.bin("-",v1637,R.num("1")))
end
if R.bin("<",v1637,v1636) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1635,v1636,v1637) end

end
return R.None
end end
error("no matching clause for proj_trim") end)
v1558["proj_trim"] = v1561
v1562 = R.fn("proj_split_lines",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1638 = R.patternArg(A,K,0,"src")

do
local v1639 = R.list()
local v1640 = R.num("1")
local v1641 = R.num("1")
local v1642 = R.call(P["len"],v1638)
while R.bin("<=",v1641,v1642) do
local v1643 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1638,v1641)
if (R.bin("==",v1643,R.num("10")) or R.bin("==",v1643,R.num("13"))) then
R.call(P["push_back"],v1639,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1638,v1640,R.bin("-",v1641,R.num("1"))))
if ((R.bin("==",v1643,R.num("13")) and R.bin("<=",R.bin("+",v1641,R.num("1")),v1642)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1638,R.bin("+",v1641,R.num("1"))),R.num("10"))) then
v1641 = R.assign(v1641,R.bin("+",v1641,R.num("1")))
end
v1640 = R.assign(v1640,R.bin("+",v1641,R.num("1")))
end
v1641 = R.assign(v1641,R.bin("+",v1641,R.num("1")))
end
if R.bin("<=",v1640,v1642) then
R.call(P["push_back"],v1639,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1638,v1640,v1642))
end
do return v1639 end

end
return R.None
end end
error("no matching clause for proj_split_lines") end)
v1558["proj_split_lines"] = v1562
v1563 = R.fn("proj_find_byte",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","target","from"},false,false) then
local v1644 = R.patternArg(A,K,0,"s")
local v1645 = R.patternArg(A,K,1,"target")
local v1646 = R.patternArg(A,K,2,"from")

do
local v1647 = v1646
local v1648 = R.call(P["len"],v1644)
while R.bin("<=",v1647,v1648) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1644,v1647),v1645) then
do return v1647 end
end
v1647 = R.assign(v1647,R.bin("+",v1647,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_byte") end)
v1558["proj_find_byte"] = v1563
v1564 = R.fn("proj_find_sub",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","needle"},false,false) then
local v1649 = R.patternArg(A,K,0,"s")
local v1650 = R.patternArg(A,K,1,"needle")

do
local v1651 = R.call(P["len"],v1649)
local v1652 = R.call(P["len"],v1650)
if R.bin("==",v1652,R.num("0")) then
do return R.num("1") end
end
local v1653 = R.num("1")
while R.bin("<=",R.bin("-",R.bin("+",v1653,v1652),R.num("1")),v1651) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1649,v1653,R.bin("-",R.bin("+",v1653,v1652),R.num("1"))),v1650) then
do return v1653 end
end
v1653 = R.assign(v1653,R.bin("+",v1653,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_sub") end)
v1558["proj_find_sub"] = v1564
v1565 = R.fn("proj_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1654 = R.patternArg(A,K,0,"s")

do
local v1655 = R.call(v1563,v1654,R.num("34"),R.num("1"))
if R.bin("<",v1655,R.num("0")) then
do return "" end
end
local v1656 = R.call(v1563,v1654,R.num("34"),R.bin("+",v1655,R.num("1")))
if R.bin("<",v1656,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1654,R.bin("+",v1655,R.num("1")),R.bin("-",v1656,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_quoted") end)
v1558["proj_quoted"] = v1565
v1566 = R.fn("proj_all_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1657 = R.patternArg(A,K,0,"s")

do
local v1658 = R.list()
local v1659 = R.num("1")
local v1660 = R.call(P["len"],v1657)
while R.bin("<=",v1659,v1660) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1657,v1659),R.num("34")) then
local v1661 = R.call(v1563,v1657,R.num("34"),R.bin("+",v1659,R.num("1")))
if R.bin("<",v1661,R.num("0")) then
do return v1658 end
end
R.call(P["push_back"],v1658,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1657,R.bin("+",v1659,R.num("1")),R.bin("-",v1661,R.num("1"))))
v1659 = R.assign(v1659,R.bin("+",v1661,R.num("1")))
else
v1659 = R.assign(v1659,R.bin("+",v1659,R.num("1")))
end
end
do return v1658 end

end
return R.None
end end
error("no matching clause for proj_all_quoted") end)
v1558["proj_all_quoted"] = v1566
v1567 = R.fn("proj_attr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"rest","key"},false,false) then
local v1662 = R.patternArg(A,K,0,"rest")
local v1663 = R.patternArg(A,K,1,"key")

do
local v1664 = R.call(v1564,v1662,v1663)
if R.bin("<",v1664,R.num("0")) then
do return "" end
end
local v1665 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1662,R.bin("+",v1664,R.call(P["len"],v1663)),R.call(P["len"],v1662))
local v1666 = R.call(v1563,v1665,R.num("61"),R.num("1"))
if R.bin("<",v1666,R.num("0")) then
do return "" end
end
do return R.call(v1565,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1665,R.bin("+",v1666,R.num("1")),R.call(P["len"],v1665))) end

end
return R.None
end end
error("no matching clause for proj_attr") end)
v1558["proj_attr"] = v1567
v1568 = R.fn("proj_lower",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1667 = R.patternArg(A,K,0,"s")

do
local v1668 = R.list()
local v1669 = R.num("1")
local v1670 = R.call(P["len"],v1667)
while R.bin("<=",v1669,v1670) do
local v1671 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1667,v1669)
if (R.bin(">=",v1671,R.num("65")) and R.bin("<=",v1671,R.num("90"))) then
v1671 = R.assign(v1671,R.bin("+",v1671,R.num("32")))
end
R.call(P["push_back"],v1668,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v1671))
v1669 = R.assign(v1669,R.bin("+",v1669,R.num("1")))
end
do return R.call(P["join"],v1668,"") end

end
return R.None
end end
error("no matching clause for proj_lower") end)
v1558["proj_lower"] = v1568
v1569 = R.fn("proj_repo_normalize",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1672 = R.patternArg(A,K,0,"s")

do
local v1673 = R.call(v1561,v1672)
while (R.bin(">",R.call(P["len"],v1673),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1673,R.call(P["len"],v1673)),R.num("47"))) do
v1673 = R.assign(v1673,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1673,R.num("1"),R.bin("-",R.call(P["len"],v1673),R.num("1"))))
end
if (R.bin(">=",R.call(P["len"],v1673),R.num("4")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1673,R.bin("-",R.call(P["len"],v1673),R.num("3")),R.call(P["len"],v1673)),".git")) then
v1673 = R.assign(v1673,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1673,R.num("1"),R.bin("-",R.call(P["len"],v1673),R.num("4"))))
end
while (R.bin(">",R.call(P["len"],v1673),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1673,R.call(P["len"],v1673)),R.num("47"))) do
v1673 = R.assign(v1673,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1673,R.num("1"),R.bin("-",R.call(P["len"],v1673),R.num("1"))))
end
if R.call(v1559,v1673,"https://") then
v1673 = R.assign(v1673,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1673,R.num("9"),R.call(P["len"],v1673)))
end
if R.call(v1559,v1673,"github.com/") then
do return R.call(v1568,v1673) end
end
do return v1673 end

end
return R.None
end end
error("no matching clause for proj_repo_normalize") end)
v1558["proj_repo_normalize"] = v1569
v1570 = R.fn("parse_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1674 = R.patternArg(A,K,0,"src")

do
local v1675 = ""
local v1676 = R.list()
local v1677 = R.list()
local v1678 = R.list()
local v1679 = ""
local v1680 = R.list()
local v1681 = R.list()
local v1682 = ""
for v1683 in R.iter(R.call(v1562,v1674)) do
if true then
local v1684 = v1683

local v1685 = R.call(v1561,v1684)
if R.bin("==",R.call(P["len"],v1685),R.num("0")) then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.num("1"),R.num("1")),"#") then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.num("1"),R.num("1")),"[") then
local v1686 = R.call(v1563,v1685,R.num("93"),R.num("2"))
if R.bin(">",v1686,R.num("0")) then
v1682 = R.assign(v1682,R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.num("2"),R.bin("-",v1686,R.num("1")))))
end
elseif (R.bin("==",v1682,"") and R.call(v1559,v1685,"module")) then
local v1687 = R.call(v1563,v1685,R.num("61"),R.num("1"))
if R.bin(">",v1687,R.num("0")) then
v1675 = R.assign(v1675,R.call(v1569,R.call(v1565,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.bin("+",v1687,R.num("1")),R.call(P["len"],v1685)))))
end
elseif (R.bin("==",v1682,"") and R.call(v1559,v1685,"targets")) then
local v1688 = R.call(v1563,v1685,R.num("61"),R.num("1"))
if R.bin(">",v1688,R.num("0")) then
for v1689 in R.iter(R.call(v1566,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.bin("+",v1688,R.num("1")),R.call(P["len"],v1685)))) do
if true then
local v1690 = v1689

R.call(P["push_back"],v1680,v1690)
end end
end
elseif (R.bin("==",v1682,"") and R.call(v1559,v1685,"target")) then
local v1691 = R.call(v1563,v1685,R.num("61"),R.num("1"))
if R.bin(">",v1691,R.num("0")) then
v1679 = R.assign(v1679,R.call(v1565,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.bin("+",v1691,R.num("1")),R.call(P["len"],v1685))))
end
elseif R.bin("==",v1682,"dependencies") then
local v1692 = R.call(v1563,v1685,R.num("61"),R.num("1"))
if R.bin(">",v1692,R.num("0")) then
local v1693 = R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.num("1"),R.bin("-",v1692,R.num("1"))))
local v1694 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.bin("+",v1692,R.num("1")),R.call(P["len"],v1685))
R.call(P["push_back"],v1676,R.list(v1693,R.call(v1569,R.call(v1567,v1694,"git")),R.call(v1567,v1694,"version"),R.call(v1567,v1694,"kind"),R.call(v1567,v1694,"entry"),R.call(v1567,v1694,"cdef")))
end
elseif R.bin("==",v1682,"replace") then
local v1695 = R.call(v1563,v1685,R.num("61"),R.num("1"))
if R.bin(">",v1695,R.num("0")) then
local v1696 = R.call(v1569,R.call(v1565,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.num("1"),R.bin("-",v1695,R.num("1")))))
local v1697 = R.call(v1565,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.bin("+",v1695,R.num("1")),R.call(P["len"],v1685)))
R.call(P["push_back"],v1677,R.list(v1696,v1697))
end
elseif R.bin("==",v1682,"workspace") then
if R.call(v1559,v1685,"members") then
local v1698 = R.call(v1563,v1685,R.num("61"),R.num("1"))
if R.bin(">",v1698,R.num("0")) then
for v1699 in R.iter(R.call(v1566,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.bin("+",v1698,R.num("1")),R.call(P["len"],v1685)))) do
if true then
local v1700 = v1699

R.call(P["push_back"],v1678,v1700)
end end
end
end
elseif R.bin("==",v1682,"external") then
local v1701 = R.call(v1563,v1685,R.num("61"),R.num("1"))
if R.bin(">",v1701,R.num("0")) then
local v1702 = R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.num("1"),R.bin("-",v1701,R.num("1"))))
local v1703 = R.call(v1565,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1685,R.bin("+",v1701,R.num("1")),R.call(P["len"],v1685)))
R.call(P["push_back"],v1681,R.list(v1702,v1703))
end
end
end end
do return R.list(v1675,v1676,v1677,v1678,v1679,v1680,v1681) end

end
return R.None
end end
error("no matching clause for parse_manifest") end)
v1558["parse_manifest"] = v1570
v1571 = R.fn("project_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1704 = R.patternArg(A,K,0,"root")

do
local v1705 = R.call(P["read_file"],R.bin("+",v1704,"/simp.toml"))
if R.call(P["is_err"],v1705) then
do return R.list() end
end
do return R.call(v1570,R.call(P["unwrap"],v1705)) end

end
return R.None
end end
error("no matching clause for project_manifest") end)
v1558["project_manifest"] = v1571
v1572 = R.fn("proj_toml_array",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v1706 = R.patternArg(A,K,0,"items")

do
if R.bin("==",R.call(P["len"],v1706),R.num("0")) then
do return "[]" end
end
local v1707 = R.list()
for v1708 in R.iter(v1706) do
if true then
local v1709 = v1708

R.call(P["push_back"],v1707,R.bin("+",R.bin("+","'",v1709),"'"))
end end
do return R.bin("+",R.bin("+","[",R.call(P["join"],v1707,", ")),"]") end

end
return R.None
end end
error("no matching clause for proj_toml_array") end)
v1558["proj_toml_array"] = v1572
v1573 = R.fn("proj_find_pair",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","key"},false,false) then
local v1710 = R.patternArg(A,K,0,"items")
local v1711 = R.patternArg(A,K,1,"key")

do
for v1712 in R.iter(v1710) do
if true then
local v1713 = v1712

if R.bin("==",R.get(v1713,R.num("0")),v1711) then
do return v1713 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for proj_find_pair") end)
v1558["proj_find_pair"] = v1573
v1574 = R.fn("project_normalized_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1714 = R.patternArg(A,K,0,"root")

do
local v1715 = R.call(P["read_file"],R.bin("+",v1714,"/simp.toml"))
if R.call(P["is_err"],v1715) then
R.call(v293["fail"],R.bin("+","not a Simp project: ",v1714))
end
local v1716 = R.call(v1570,R.call(P["unwrap"],v1715))
local v1717 = R.get(v1716,R.num("0"))
local v1718 = R.get(v1716,R.num("1"))
local v1719 = R.get(v1716,R.num("2"))
local v1720 = R.get(v1716,R.num("3"))
local v1721 = R.get(v1716,R.num("4"))
if R.bin("==",v1721,"") then
v1721 = R.assign(v1721,"luajit")
end
local v1722 = R.get(v1716,R.num("5"))
local v1723 = R.get(v1716,R.num("6"))
local v1724 = R.list(R.bin("+",R.bin("+","module = '",v1717),"'"),R.bin("+",R.bin("+","target = '",v1721),"'"),R.bin("+","targets = ",R.call(v1572,v1722)),"")
if R.bin(">",R.call(P["len"],v1718),R.num("0")) then
R.call(P["push_back"],v1724,"[dependencies]")
local v1725 = R.list()
for v1726 in R.iter(v1718) do
if true then
local v1727 = v1726

R.call(P["push_back"],v1725,R.get(v1727,R.num("0")))
end end
v1725 = R.assign(v1725,R.call(v1596,v1725))
for v1728 in R.iter(v1725) do
if true then
local v1729 = v1728

local v1730 = R.call(v1573,v1718,v1729)
R.call(P["push_back"],v1724,R.bin("+",R.bin("+","[dependencies.",v1729),"]"))
R.call(P["push_back"],v1724,R.bin("+",R.bin("+","git = '",R.get(v1730,R.num("1"))),"'"))
R.call(P["push_back"],v1724,R.bin("+",R.bin("+","version = '",R.get(v1730,R.num("2"))),"'"))
if R.bin("!=",R.get(v1730,R.num("3")),"") then
R.call(P["push_back"],v1724,R.bin("+",R.bin("+","kind = '",R.get(v1730,R.num("3"))),"'"))
end
if R.bin("!=",R.get(v1730,R.num("4")),"") then
R.call(P["push_back"],v1724,R.bin("+",R.bin("+","entry = '",R.get(v1730,R.num("4"))),"'"))
end
if (R.bin(">",R.call(P["len"],v1730),R.num("5")) and R.bin("!=",R.get(v1730,R.num("5")),"")) then
R.call(P["push_back"],v1724,R.bin("+",R.bin("+","cdef = '",R.get(v1730,R.num("5"))),"'"))
end
R.call(P["push_back"],v1724,"")
end end
end
R.call(P["push_back"],v1724,"[replace]")
local v1731 = R.list()
for v1732 in R.iter(v1719) do
if true then
local v1733 = v1732

R.call(P["push_back"],v1731,R.get(v1733,R.num("0")))
end end
v1731 = R.assign(v1731,R.call(v1596,v1731))
for v1734 in R.iter(v1731) do
if true then
local v1735 = v1734

local v1736 = R.call(v1573,v1719,v1735)
R.call(P["push_back"],v1724,R.bin("+",R.bin("+",R.bin("+",R.bin("+","'",v1735),"' = '"),R.get(v1736,R.num("1"))),"'"))
end end
if R.bin(">",R.call(P["len"],v1731),R.num("0")) then
R.call(P["push_back"],v1724,"")
end
R.call(P["push_back"],v1724,"[workspace]")
R.call(P["push_back"],v1724,R.bin("+","members = ",R.call(v1572,v1720)))
if R.bin(">",R.call(P["len"],v1723),R.num("0")) then
R.call(P["push_back"],v1724,"")
R.call(P["push_back"],v1724,"[external]")
local v1737 = R.list()
for v1738 in R.iter(v1723) do
if true then
local v1739 = v1738

R.call(P["push_back"],v1737,R.get(v1739,R.num("0")))
end end
v1737 = R.assign(v1737,R.call(v1596,v1737))
for v1740 in R.iter(v1737) do
if true then
local v1741 = v1740

local v1742 = R.call(v1573,v1723,v1741)
R.call(P["push_back"],v1724,R.bin("+",R.bin("+",R.bin("+",v1741," = '"),R.get(v1742,R.num("1"))),"'"))
end end
end
do return R.bin("+",R.call(P["join"],v1724,"\n"),"\n") end

end
return R.None
end end
error("no matching clause for project_normalized_manifest") end)
v1558["project_normalized_manifest"] = v1574
v1575 = R.fn("project_is_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"path"},false,false) then
local v1743 = R.patternArg(A,K,0,"path")

do
do return (not R.call(P["is_err"],R.call(P["read_file"],R.bin("+",v1743,"/simp.toml")))) end

end
return R.None
end end
error("no matching clause for project_is_dir") end)
v1558["project_is_dir"] = v1575
v1576 = R.fn("project_entry_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1744 = R.patternArg(A,K,0,"root")

do
local v1745 = R.call(P["read_file"],R.bin("+",v1744,"/src/main.simp"))
local v1746 = R.call(P["read_file"],R.bin("+",v1744,"/src/lib.simp"))
if (not R.call(P["is_err"],v1745)) then
if (not R.call(P["is_err"],v1746)) then
do return R.bin("+",R.bin("+",R.call(P["unwrap"],v1746),"\n"),R.call(P["unwrap"],v1745)) end
end
do return R.call(P["unwrap"],v1745) end
end
if (not R.call(P["is_err"],v1746)) then
do return R.call(P["unwrap"],v1746) end
end
R.call(v293["fail"],"project has neither src/main.simp nor src/lib.simp")
do return "" end

end
return R.None
end end
error("no matching clause for project_entry_source") end)
v1558["project_entry_source"] = v1576
v1577 = R.fn("project_lookup_local",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"local_dirs","repo"},false,false) then
local v1747 = R.patternArg(A,K,0,"local_dirs")
local v1748 = R.patternArg(A,K,1,"repo")

do
local v1749 = R.bin("-",R.call(P["len"],v1747),R.num("1"))
while R.bin(">=",v1749,R.num("0")) do
if R.bin("==",R.get(R.get(v1747,v1749),R.num("0")),v1748) then
do return R.get(R.get(v1747,v1749),R.num("1")) end
end
v1749 = R.assign(v1749,R.bin("-",v1749,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for project_lookup_local") end)
v1558["project_lookup_local"] = v1577
v1578 = R.fn("project_parse_units",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dir","ctx"},false,false) then
local v1750 = R.patternArg(A,K,0,"src")
local v1751 = R.patternArg(A,K,1,"dir")
local v1752 = R.patternArg(A,K,2,"ctx")

do
R.call(v641["set_lex_file"],R.bin("+",v1751,"/lib.simp"))
R.call(v293["set_source_file"],R.bin("+",v1751,"/lib.simp"))
local v1753 = R.call(v641["lex"],v1750)
local v1754 = R.list(v1753,R.num("0"),false,R.list())
local v1755 = R.call(v293["parse_program"],v1754)
R.call(v723["resolve_uses"],v1755,v1751,v1752)
do return v1755 end

end
return R.None
end end
error("no matching clause for project_parse_units") end)
v1558["project_parse_units"] = v1578
v1579 = R.fn("project_local_dirs",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v1756 = R.patternArg(A,K,0,"root")
local v1757 = R.patternArg(A,K,1,"manifest")

do
local v1758 = R.list()
for v1759 in R.iter(R.get(v1757,R.num("3"))) do
if true then
local v1760 = v1759

local v1761 = R.bin("+",R.bin("+",v1756,"/"),v1760)
local v1762 = R.call(v1571,v1761)
if (R.bin(">",R.call(P["len"],v1762),R.num("0")) and R.bin("!=",R.get(v1762,R.num("0")),"")) then
R.call(P["push_back"],v1758,R.list(R.get(v1762,R.num("0")),v1761))
end
end end
for v1763 in R.iter(R.get(v1757,R.num("2"))) do
if true then
local v1764 = v1763

R.call(P["push_back"],v1758,R.list(R.get(v1764,R.num("0")),R.bin("+",R.bin("+",v1756,"/"),R.get(v1764,R.num("1")))))
end end
do return v1758 end

end
return R.None
end end
error("no matching clause for project_local_dirs") end)
v1558["project_local_dirs"] = v1579
v1580 = R.fn("proj_alloc_var",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v1765 = R.patternArg(A,K,0,"ctx")
local v1766 = R.patternArg(A,K,1,"prefix")

do
local v1767 = R.get(v1765,R.num("11"))
local v1768 = R.get(v1767,R.num("0"))
R.set(v1767,R.num("0"),R.bin("+",v1768,R.num("1")))
do return R.bin("+",R.bin("+","_",v1766),R.call(R["str"],v1768)) end

end
return R.None
end end
error("no matching clause for proj_alloc_var") end)
v1558["proj_alloc_var"] = v1580
v1581 = R.fn("proj_add_prelude_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","line"},false,false) then
local v1769 = R.patternArg(A,K,0,"ctx")
local v1770 = R.patternArg(A,K,1,"line")

do
R.call(P["push_back"],R.get(v1769,R.num("15")),v1770)
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_add_prelude_line") end)
v1558["proj_add_prelude_line"] = v1581
v1582 = R.fn("proj_add_external_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","alias","var"},false,false) then
local v1771 = R.patternArg(A,K,0,"ctx")
local v1772 = R.patternArg(A,K,1,"alias")
local v1773 = R.patternArg(A,K,2,"var")

do
R.call(P["push_back"],R.get(v1771,R.num("10")),R.list(v1772,v1773))
R.call(P["push_back"],R.get(v1771,R.num("14")),v1772)
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_add_external_binding") end)
v1558["proj_add_external_binding"] = v1582
v1583 = R.fn("proj_lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1774 = R.patternArg(A,K,0,"s")

do
local v1775 = R.list()
R.call(P["push_back"],v1775,"\"")
local v1776 = R.num("1")
local v1777 = R.call(P["len"],v1774)
while R.bin("<=",v1776,v1777) do
local v1778 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1774,v1776)
if R.bin("==",v1778,R.num("34")) then
R.call(P["push_back"],v1775,"\\\"")
elseif R.bin("==",v1778,R.num("92")) then
R.call(P["push_back"],v1775,"\\\\")
elseif R.bin("==",v1778,R.num("10")) then
R.call(P["push_back"],v1775,"\\n")
elseif R.bin("==",v1778,R.num("13")) then
R.call(P["push_back"],v1775,"\\r")
elseif R.bin("==",v1778,R.num("9")) then
R.call(P["push_back"],v1775,"\\t")
else
R.call(P["push_back"],v1775,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1774,v1776,v1776))
end
v1776 = R.assign(v1776,R.bin("+",v1776,R.num("1")))
end
R.call(P["push_back"],v1775,"\"")
do return R.call(P["join"],v1775,"") end

end
return R.None
end end
error("no matching clause for proj_lua_quote") end)
v1558["proj_lua_quote"] = v1583
v1584 = R.fn("proj_install_lua_dep",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","dir","entry","ctx"},false,false) then
local v1779 = R.patternArg(A,K,0,"alias")
local v1780 = R.patternArg(A,K,1,"dir")
local v1781 = R.patternArg(A,K,2,"entry")
local v1782 = R.patternArg(A,K,3,"ctx")

do
if ((((R.bin("==",v1781,"") or R.bin("<",R.call(P["len"],v1781),R.num("4"))) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1781,R.bin("-",R.call(P["len"],v1781),R.num("3")),R.call(P["len"],v1781)),".lua")) or R.bin(">=",R.call(v1564,v1781,".."),R.num("0"))) or R.call(v1559,v1781,"/")) then
R.call(v293["fail"],R.bin("+","invalid Lua entry ",v1781))
end
local v1783 = R.bin("+",R.bin("+",v1780,"/"),v1781)
local v1784 = R.call(P["read_file"],v1783)
if R.call(P["is_err"],v1784) then
R.call(v293["fail"],R.bin("+","missing Lua dependency entry ",v1783))
end
local v1785 = R.call(P["unwrap"],v1784)
if R.call(v1559,v1785,"#!") then
v1785 = R.assign(v1785,R.bin("+","--",v1785))
end
local v1786 = R.call(v1580,v1782,"dep")
R.call(v1582,v1782,v1779,v1786)
R.call(v1581,v1782,R.bin("+",R.bin("+","local ",v1786)," = {__module=true}"))
R.call(v1581,v1782,"do")
R.call(v1581,v1782,"    local loader = loadstring or load")
R.call(v1581,v1782,R.bin("+",R.bin("+",R.bin("+",R.bin("+","    local chunk = assert(loader(",R.call(v1583,v1785)),", "),R.call(v1583,R.bin("+",R.bin("+",R.bin("+","@",v1779),"/"),v1781))),"))"))
R.call(v1581,v1782,"    local value = chunk()")
R.call(v1581,v1782,"    assert(type(value) == 'table' or type(value) == 'function', 'Lua entry must return a table or function')")
R.call(v1581,v1782,"    if type(value) == 'function' then value = {default = value} end")
R.call(v1581,v1782,R.bin("+",R.bin("+","    for k, v in pairs(value) do ",v1786),"[tostring(k)] = v end"))
R.call(v1581,v1782,"end")
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_install_lua_dep") end)
v1558["proj_install_lua_dep"] = v1584
v1585 = R.fn("proj_c_has",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","sub"},false,false) then
local v1787 = R.patternArg(A,K,0,"s")
local v1788 = R.patternArg(A,K,1,"sub")

do
do return R.bin(">=",R.call(v1564,v1787,v1788),R.num("0")) end

end
return R.None
end end
error("no matching clause for proj_c_has") end)
v1558["proj_c_has"] = v1585
v1586 = R.fn("proj_c_first_word",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1789 = R.patternArg(A,K,0,"s")

do
local v1790 = R.num("1")
local v1791 = R.list()
while R.bin("<=",v1790,R.call(P["len"],v1789)) do
local v1792 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1789,v1790)
if (((R.bin(">=",v1792,R.num("65")) and R.bin("<=",v1792,R.num("90"))) or (R.bin(">=",v1792,R.num("97")) and R.bin("<=",v1792,R.num("122")))) or R.bin("==",v1792,R.num("95"))) then
R.call(P["push_back"],v1791,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1789,v1790,v1790))
v1790 = R.assign(v1790,R.bin("+",v1790,R.num("1")))
else
break
end
end
do return R.call(P["join"],v1791,"") end

end
return R.None
end end
error("no matching clause for proj_c_first_word") end)
v1558["proj_c_first_word"] = v1586
v1587 = R.fn("proj_c_skip_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1793 = R.patternArg(A,K,0,"s")

do
local v1794 = R.call(v1586,v1793)
do return (((((((((((((((R.bin("==",v1794,"if") or R.bin("==",v1794,"for")) or R.bin("==",v1794,"while")) or R.bin("==",v1794,"switch")) or R.bin("==",v1794,"return")) or R.bin("==",v1794,"else")) or R.bin("==",v1794,"sizeof")) or R.bin("==",v1794,"typedef")) or R.bin("==",v1794,"struct")) or R.bin("==",v1794,"enum")) or R.bin("==",v1794,"union")) or R.bin("==",v1794,"static")) or R.call(v1559,v1793,"#")) or R.call(v1559,v1793,"//")) or R.call(v1559,v1793,"/*")) or R.call(v1559,v1793,"*")) end

end
return R.None
end end
error("no matching clause for proj_c_skip_line") end)
v1558["proj_c_skip_line"] = v1587
v1588 = R.fn("proj_c_type",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"words"},false,false) then
local v1795 = R.patternArg(A,K,0,"words")

do
local v1796 = R.bin("+",R.bin("+"," ",v1795)," ")
if (R.call(v1585,v1796," char ") and R.call(v1585,v1796,"*")) then
do return R.list("const char *","string") end
end
if R.call(v1585,v1796," void ") then
do return R.list("void","void") end
end
if R.call(v1585,v1796," double ") then
do return R.list("double","number") end
end
if R.call(v1585,v1796," float ") then
do return R.list("float","number") end
end
if R.call(v1585,v1796," long long ") then
do return R.list("long long","integer") end
end
if R.call(v1585,v1796," unsigned long ") then
do return R.list("unsigned long","integer") end
end
if R.call(v1585,v1796," unsigned int ") then
do return R.list("unsigned int","integer") end
end
if R.call(v1585,v1796," unsigned ") then
do return R.list("unsigned int","integer") end
end
if R.call(v1585,v1796," long ") then
do return R.list("long","integer") end
end
if R.call(v1585,v1796," short ") then
do return R.list("short","integer") end
end
if R.call(v1585,v1796," size_t ") then
do return R.list("size_t","integer") end
end
if R.call(v1585,v1796," int ") then
do return R.list("int","integer") end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for proj_c_type") end)
v1558["proj_c_type"] = v1588
v1589 = R.fn("proj_c_parse_param",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"param"},false,false) then
local v1797 = R.patternArg(A,K,0,"param")

do
local v1798 = R.call(v1561,v1797)
if (R.bin("==",v1798,"") or R.bin("==",v1798,"void")) then
do return R.list() end
end
local v1799 = R.call(v1588,v1798)
if R.bin("==",R.call(P["len"],v1799),R.num("0")) then
R.call(v293["fail"],R.bin("+","unsupported C parameter type ",v1798))
end
do return v1799 end

end
return R.None
end end
error("no matching clause for proj_c_parse_param") end)
v1558["proj_c_parse_param"] = v1589
v1590 = R.fn("proj_c_parse_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line"},false,false) then
local v1800 = R.patternArg(A,K,0,"line")

do
local v1801 = R.call(v1561,v1800)
if (R.bin("==",R.call(P["len"],v1801),R.num("0")) or R.call(v1587,v1801)) then
do return R.list() end
end
local v1802 = R.call(v1563,v1801,R.num("40"),R.num("1"))
if R.bin("<=",v1802,R.num("1")) then
do return R.list() end
end
local v1803 = R.bin("-",v1802,R.num("1"))
while (R.bin(">=",v1803,R.num("1")) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1801,v1803),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1801,v1803),R.num("9")))) do
v1803 = R.assign(v1803,R.bin("-",v1803,R.num("1")))
end
local v1804 = v1803
while R.bin(">=",v1804,R.num("1")) do
local v1805 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1801,v1804)
if ((((R.bin(">=",v1805,R.num("65")) and R.bin("<=",v1805,R.num("90"))) or (R.bin(">=",v1805,R.num("97")) and R.bin("<=",v1805,R.num("122")))) or (R.bin(">=",v1805,R.num("48")) and R.bin("<=",v1805,R.num("57")))) or R.bin("==",v1805,R.num("95"))) then
v1804 = R.assign(v1804,R.bin("-",v1804,R.num("1")))
else
break
end
end
local v1806 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1801,R.bin("+",v1804,R.num("1")),v1803)
if R.bin("==",v1806,"") then
do return R.list() end
end
local v1807 = R.call(v1563,v1801,R.num("41"),R.bin("+",v1802,R.num("1")))
if R.bin("<",v1807,R.num("0")) then
do return R.list() end
end
local v1808 = R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1801,R.bin("+",v1807,R.num("1")),R.call(P["len"],v1801)))
if ((R.bin("!=",v1808,"") and (not R.call(v1559,v1808,"{"))) and (not R.call(v1559,v1808,";"))) then
do return R.list() end
end
local v1809 = R.call(v1588,R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1801,R.num("1"),v1804)))
if R.bin("==",R.call(P["len"],v1809),R.num("0")) then
do return R.list() end
end
local v1810 = R.list()
local v1811 = R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1801,R.bin("+",v1802,R.num("1")),R.bin("-",v1807,R.num("1"))))
if (R.bin("!=",v1811,"") and R.bin("!=",v1811,"void")) then
local v1812 = R.num("1")
local v1813 = R.num("1")
while R.bin("<=",v1813,R.call(P["len"],v1811)) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1811,v1813),R.num("44")) then
local v1814 = R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1811,v1812,R.bin("-",v1813,R.num("1"))))
if R.bin("!=",v1814,"") then
R.call(P["push_back"],v1810,R.call(v1589,v1814))
end
v1812 = R.assign(v1812,R.bin("+",v1813,R.num("1")))
end
v1813 = R.assign(v1813,R.bin("+",v1813,R.num("1")))
end
local v1815 = R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1811,v1812,R.call(P["len"],v1811)))
if R.bin("!=",v1815,"") then
R.call(P["push_back"],v1810,R.call(v1589,v1815))
end
end
do return R.list(v1806,R.get(v1809,R.num("0")),R.get(v1809,R.num("1")),v1810) end

end
return R.None
end end
error("no matching clause for proj_c_parse_line") end)
v1558["proj_c_parse_line"] = v1590
v1591 = R.fn("proj_c_functions",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1816 = R.patternArg(A,K,0,"src")

do
local v1817 = R.list()
local v1818 = R.list()
for v1819 in R.iter(R.call(v1562,v1816)) do
if true then
local v1820 = v1819

local v1821 = R.call(v1590,v1820)
if (R.bin(">",R.call(P["len"],v1821),R.num("0")) and (not R.call(v1560,v1818,R.get(v1821,R.num("0"))))) then
R.call(P["push_back"],v1818,R.get(v1821,R.num("0")))
R.call(P["push_back"],v1817,v1821)
end
end end
do return v1817 end

end
return R.None
end end
error("no matching clause for proj_c_functions") end)
v1558["proj_c_functions"] = v1591
v1592 = R.fn("proj_install_c_dep",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","dir","entry","cdef_extra","ctx"},false,false) then
local v1822 = R.patternArg(A,K,0,"alias")
local v1823 = R.patternArg(A,K,1,"dir")
local v1824 = R.patternArg(A,K,2,"entry")
local v1825 = R.patternArg(A,K,3,"cdef_extra")
local v1826 = R.patternArg(A,K,4,"ctx")

do
if ((((R.bin("==",v1824,"") or R.bin("<",R.call(P["len"],v1824),R.num("3"))) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1824,R.bin("-",R.call(P["len"],v1824),R.num("1")),R.call(P["len"],v1824)),".c")) or R.bin(">=",R.call(v1564,v1824,".."),R.num("0"))) or R.call(v1559,v1824,"/")) then
R.call(v293["fail"],R.bin("+","invalid C entry ",v1824))
end
local v1827 = R.bin("+",R.bin("+",v1823,"/"),v1824)
local v1828 = R.call(P["read_file"],v1827)
if R.call(P["is_err"],v1828) then
R.call(v293["fail"],R.bin("+","missing C dependency entry ",v1827))
end
local v1829 = R.call(P["unwrap"],v1828)
local v1830 = R.call(v1591,v1829)
if R.bin("==",R.call(P["len"],v1830),R.num("0")) then
R.call(v293["fail"],R.bin("+","no C functions found in ",v1827))
end
local v1831 = R.bin("+",R.bin("+",R.call(v1606),"/c/"),R.call(R["sha256"],v1829))
R.call(R["make_dir"],v1831)
local v1832 = R.bin("+",v1831,"/lib.so")
if (not R.call(R["path_exists"],v1832)) then
local v1833 = R.call(v1605,"CC")
if R.bin("==",v1833,"") then
v1833 = R.assign(v1833,"cc")
end
local v1834 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1833," -shared -fPIC -O2 -o "),R.call(R["shell_quote"],v1832))," "),R.call(R["shell_quote"],v1827))," -lm")
local v1835 = R.call(R["run_command"],v1834)
if R.bin("!=",R.get(v1835,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v1831)
R.call(v293["fail"],R.bin("+",R.bin("+",R.bin("+","compile C dependency ",v1822),": "),R.call(v1561,R.get(v1835,R.num("1")))))
end
end
local v1836 = R.list()
for v1837 in R.iter(v1830) do
if true then
local v1838 = v1837

local v1839 = R.list()
for v1840 in R.iter(R.get(v1838,R.num("3"))) do
if true then
local v1841 = v1840

R.call(P["push_back"],v1839,R.get(v1841,R.num("0")))
end end
if R.bin("==",R.call(P["len"],v1839),R.num("0")) then
R.call(P["push_back"],v1839,"void")
end
R.call(P["push_back"],v1836,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.get(v1838,R.num("1"))," "),R.get(v1838,R.num("0"))),"("),R.call(P["join"],v1839,", ")),");"))
end end
if R.bin("!=",v1825,"") then
v1836 = R.assign(v1836,R.list(v1825))
end
local v1842 = R.call(P["join"],v1836,"\n")
local v1843 = R.call(v1580,v1826,"dep")
R.call(v1582,v1826,v1822,v1843)
R.call(v1581,v1826,R.bin("+",R.bin("+","local ",v1843)," = {__module=true}"))
R.call(v1581,v1826,"do")
R.call(v1581,v1826,"    local ok, ffi = pcall(require, 'ffi')")
R.call(v1581,v1826,"    assert(ok, 'C dependency requires LuaJIT FFI')")
R.call(v1581,v1826,R.bin("+",R.bin("+","    ffi.cdef(",R.call(v1583,v1842)),")"))
R.call(v1581,v1826,R.bin("+",R.bin("+","    local lib = ffi.load(",R.call(v1583,v1832)),")"))
R.call(v1581,v1826,"    local function wrap(name)")
R.call(v1581,v1826,"        return function(...) return R.cvalue(lib[name](R.cargs(...))) end")
R.call(v1581,v1826,"    end")
for v1844 in R.iter(v1830) do
if true then
local v1845 = v1844

R.call(v1581,v1826,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","    ",v1843),"[\""),R.get(v1845,R.num("0"))),"\"] = wrap(\""),R.get(v1845,R.num("0"))),"\")"))
end end
R.call(v1581,v1826,"end")
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_install_c_dep") end)
v1558["proj_install_c_dep"] = v1592
v1593 = R.fn("project_load_packages",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","ctx"},false,false) then
local v1846 = R.patternArg(A,K,0,"root")
local v1847 = R.patternArg(A,K,1,"manifest")
local v1848 = R.patternArg(A,K,2,"ctx")

do
local v1849 = R.call(v1579,v1846,v1847)
local v1850 = R.call(P["read_file"],R.bin("+",v1846,"/simp.lock"))
local v1851 = ""
if (not R.call(P["is_err"],v1850)) then
v1851 = R.assign(v1851,R.call(P["unwrap"],v1850))
end
local v1852 = R.list()
for v1853 in R.iter(R.get(v1847,R.num("1"))) do
if true then
local v1854 = v1853

local v1855 = R.get(v1854,R.num("0"))
local v1856 = R.get(v1854,R.num("1"))
local v1857 = R.get(v1854,R.num("2"))
local v1858 = R.get(v1854,R.num("3"))
local v1859 = R.get(v1854,R.num("4"))
local v1860 = ""
if R.bin(">",R.call(P["len"],v1854),R.num("5")) then
v1860 = R.assign(v1860,R.get(v1854,R.num("5")))
end
local v1861 = R.call(v1577,v1849,v1856)
if R.bin("==",v1861,"") then
local v1862 = R.call(v1613,v1851,v1856,v1857)
local v1863 = R.call(v1612,v1856,v1857,v1862)
v1861 = R.assign(v1861,R.get(v1863,R.num("0")))
end
if R.bin("==",v1858,"lua") then
R.call(v1584,v1855,v1861,v1859,v1848)
elseif R.bin("==",v1858,"c") then
R.call(v1592,v1855,v1861,v1859,v1860,v1848)
else
local v1864 = R.call(P["read_file"],R.bin("+",v1861,"/src/lib.simp"))
if R.call(P["is_err"],v1864) then
R.call(v293["fail"],R.bin("+",R.bin("+","missing package source ",v1861),"/src/lib.simp"))
end
R.call(P["push_back"],R.get(v1848,R.num("14")),v1855)
R.call(P["push_back"],v1852,R.list(v1855,R.bin("+",v1861,"/src"),R.call(P["unwrap"],v1864)))
end
end end
for v1865 in R.iter(R.get(v1847,R.num("6"))) do
if true then
local v1866 = v1865

local v1867 = R.get(v1866,R.num("0"))
local v1868 = R.get(v1866,R.num("1"))
local v1869 = R.call(v1580,v1848,"dep")
R.call(v1582,v1848,v1867,v1869)
R.call(v1581,v1848,R.bin("+",R.bin("+","local ",v1869)," = {__module=true}"))
R.call(v1581,v1848,"do")
R.call(v1581,v1848,"    local x = _G")
local v1870 = R.list()
local v1871 = R.num("1")
local v1872 = R.num("1")
while R.bin("<=",v1872,R.call(P["len"],v1868)) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1868,v1872),R.num("46")) then
R.call(P["push_back"],v1870,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1868,v1871,R.bin("-",v1872,R.num("1"))))
v1871 = R.assign(v1871,R.bin("+",v1872,R.num("1")))
end
v1872 = R.assign(v1872,R.bin("+",v1872,R.num("1")))
end
R.call(P["push_back"],v1870,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1868,v1871,R.call(P["len"],v1868)))
for v1873 in R.iter(v1870) do
if true then
local v1874 = v1873

R.call(v1581,v1848,R.bin("+",R.bin("+","    x = x[",R.call(v1583,v1874)),"]"))
end end
R.call(v1581,v1848,R.bin("+",R.bin("+","    for k, v in pairs(x) do ",v1869),"[tostring(k)] = v end"))
R.call(v1581,v1848,"end")
end end
for v1875 in R.iter(v1852) do
if true then
local v1876 = v1875

local v1877 = R.call(v1578,R.get(v1876,R.num("2")),R.get(v1876,R.num("1")),v1848)
R.call(P["push_back"],R.get(v1848,R.num("3")),R.list(R.get(v1876,R.num("0")),v1877,R.get(v1876,R.num("2"))))
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_load_packages") end)
v1558["project_load_packages"] = v1593
v1594 = R.fn("proj_hex32",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v1878 = R.patternArg(A,K,0,"n")

do
local v1879 = ""
local v1880 = R.num("0")
while R.bin("<",v1880,R.num("8")) do
local v1881 = R.bin("%",v1878,R.num("16"))
v1879 = R.assign(v1879,R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v1881,R.num("1")),R.bin("+",v1881,R.num("1"))),v1879))
v1878 = R.assign(v1878,R.bin("/",R.bin("-",v1878,v1881),R.num("16")))
v1880 = R.assign(v1880,R.bin("+",v1880,R.num("1")))
end
do return v1879 end

end
return R.None
end end
error("no matching clause for proj_hex32") end)
v1558["proj_hex32"] = v1594
v1595 = R.fn("proj_hash_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1882 = R.patternArg(A,K,0,"s")

do
local v1883 = R.num("5381")
local v1884 = R.num("1")
local v1885 = R.call(P["len"],v1882)
while R.bin("<=",v1884,v1885) do
v1883 = R.assign(v1883,R.bin("%",R.bin("+",R.bin("*",v1883,R.num("33")),R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1882,v1884)),R.num("2147483648")))
v1884 = R.assign(v1884,R.bin("+",v1884,R.num("1")))
end
do return R.call(v1594,v1883) end

end
return R.None
end end
error("no matching clause for proj_hash_text") end)
v1558["proj_hash_text"] = v1595
v1596 = R.fn("proj_sorted_strings",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v1886 = R.patternArg(A,K,0,"items")

do
local v1887 = R.list()
for v1888 in R.iter(v1886) do
if true then
local v1889 = v1888

R.call(P["push_back"],v1887,v1889)
end end
local v1890 = R.list()
while R.bin(">",R.call(P["len"],v1887),R.num("0")) do
local v1891 = R.num("0")
local v1892 = R.num("1")
while R.bin("<",v1892,R.call(P["len"],v1887)) do
if R.bin("<",R.get(v1887,v1892),R.get(v1887,v1891)) then
v1891 = R.assign(v1891,v1892)
end
v1892 = R.assign(v1892,R.bin("+",v1892,R.num("1")))
end
R.call(P["push_back"],v1890,R.get(v1887,v1891))
R.call(P["remove"],v1887,v1891)
end
do return v1890 end

end
return R.None
end end
error("no matching clause for proj_sorted_strings") end)
v1558["proj_sorted_strings"] = v1596
v1597 = R.fn("proj_hash_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1893 = R.patternArg(A,K,0,"name")

do
do return ((((R.bin("==",v1893,".git") or R.bin("==",v1893,"simp.lock")) or R.bin("==",v1893,"vendor")) or R.bin("==",v1893,"dist")) or R.bin("==",v1893,"target")) end

end
return R.None
end end
error("no matching clause for proj_hash_ignored") end)
v1558["proj_hash_ignored"] = v1597
v1598 = R.fn("proj_is_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1894 = R.patternArg(A,K,0,"name")

do
do return ((R.call(v1597,v1894) or R.bin("==",v1894,".simp")) or R.call(v1559,v1894,".simp-")) end

end
return R.None
end end
error("no matching clause for proj_is_ignored") end)
v1558["proj_is_ignored"] = v1598
v1599 = R.fn("proj_tree_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir"},false,false) then
local v1895 = R.patternArg(A,K,0,"dir")

do
local v1896 = R.list()
R.call(v1600,v1895,"",v1896)
do return R.call(R["sha256"],R.call(P["join"],v1896,"")) end

end
return R.None
end end
error("no matching clause for proj_tree_hash") end)
v1558["proj_tree_hash"] = v1599
v1600 = R.fn("proj_tree_hash_walk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","base","out"},false,false) then
local v1897 = R.patternArg(A,K,0,"dir")
local v1898 = R.patternArg(A,K,1,"base")
local v1899 = R.patternArg(A,K,2,"out")

do
for v1900 in R.iter(R.call(v1596,R.call(R["list_dir"],v1897))) do
if true then
local v1901 = v1900

if (not R.call(v1597,v1901)) then
local v1902 = R.bin("+",R.bin("+",v1897,"/"),v1901)
local v1903 = v1901
if R.bin("!=",v1898,"") then
v1903 = R.assign(v1903,R.bin("+",R.bin("+",v1898,"/"),v1901))
end
local v1904 = R.call(P["read_file"],v1902)
if R.call(P["is_err"],v1904) then
R.call(v1600,v1902,v1903,v1899)
else
R.call(P["push_back"],v1899,R.bin("+",R.bin("+",v1903,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("0"))),R.call(R["sha256"],R.call(P["unwrap"],v1904),true)))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_tree_hash_walk") end)
v1558["proj_tree_hash_walk"] = v1600
v1601 = R.fn("proj_collect_file_hashes",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","base","out"},false,false) then
local v1905 = R.patternArg(A,K,0,"dir")
local v1906 = R.patternArg(A,K,1,"base")
local v1907 = R.patternArg(A,K,2,"out")

do
for v1908 in R.iter(R.call(v1596,R.call(R["list_dir"],v1905))) do
if true then
local v1909 = v1908

if (not R.call(v1598,v1909)) then
local v1910 = R.bin("+",R.bin("+",v1905,"/"),v1909)
local v1911 = v1909
if R.bin("!=",v1906,"") then
v1911 = R.assign(v1911,R.bin("+",R.bin("+",v1906,"/"),v1909))
end
local v1912 = R.call(P["read_file"],v1910)
if R.call(P["is_err"],v1912) then
R.call(v1601,v1910,v1911,v1907)
else
R.call(P["push_back"],v1907,R.list(v1911,R.call(R["sha256"],R.call(P["unwrap"],v1912))))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_collect_file_hashes") end)
v1558["proj_collect_file_hashes"] = v1601
v1602 = R.fn("proj_copy_tree",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dst"},false,false) then
local v1913 = R.patternArg(A,K,0,"src")
local v1914 = R.patternArg(A,K,1,"dst")

do
R.call(R["make_dir"],v1914)
for v1915 in R.iter(R.call(R["list_dir"],v1913)) do
if true then
local v1916 = v1915

if (not R.call(v1598,v1916)) then
local v1917 = R.bin("+",R.bin("+",v1913,"/"),v1916)
local v1918 = R.bin("+",R.bin("+",v1914,"/"),v1916)
local v1919 = R.call(P["read_file"],v1917)
if R.call(P["is_err"],v1919) then
R.call(v1602,v1917,v1918)
else
R.call(P["unwrap"],R.call(P["write_file"],v1918,R.call(P["unwrap"],v1919)))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_copy_tree") end)
v1558["proj_copy_tree"] = v1602
v1603 = R.fn("proj_pair_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pairs","key"},false,false) then
local v1920 = R.patternArg(A,K,0,"pairs")
local v1921 = R.patternArg(A,K,1,"key")

do
for v1922 in R.iter(v1920) do
if true then
local v1923 = v1922

if R.bin("==",R.get(v1923,R.num("0")),v1921) then
do return R.get(v1923,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for proj_pair_find") end)
v1558["proj_pair_find"] = v1603
v1604 = R.fn("proj_hash_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"hashes","repo","version"},false,false) then
local v1924 = R.patternArg(A,K,0,"hashes")
local v1925 = R.patternArg(A,K,1,"repo")
local v1926 = R.patternArg(A,K,2,"version")

do
for v1927 in R.iter(v1924) do
if true then
local v1928 = v1927

if R.bin("==",R.get(v1928,R.num("0")),v1925) then
for v1929 in R.iter(R.get(v1928,R.num("1"))) do
if true then
local v1930 = v1929

if R.bin("==",R.get(v1930,R.num("0")),v1926) then
do return R.get(v1930,R.num("1")) end
end
end end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for proj_hash_find") end)
v1558["proj_hash_find"] = v1604
v1605 = R.fn("proj_env_value",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1931 = R.patternArg(A,K,0,"name")

do
local v1932 = R.call(P["env"],v1931)
if R.call(P["is_some"],v1932) then
do return R.call(P["unwrap"],v1932) end
end
do return "" end

end
return R.None
end end
error("no matching clause for proj_env_value") end)
v1558["proj_env_value"] = v1605
v1606 = R.fn("proj_cache_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v1933 = R.call(v1605,"SIMP_CACHE")
if R.bin("==",v1933,"") then
local v1934 = R.call(v1605,"HOME")
if R.bin("!=",v1934,"") then
v1933 = R.assign(v1933,R.bin("+",v1934,"/.cache/simp/mod"))
else
v1933 = R.assign(v1933,".simp-cache/mod")
end
end
if (not R.call(v1559,v1933,"/")) then
v1933 = R.assign(v1933,R.bin("+",R.bin("+",R.call(R["cwd"]),"/"),v1933))
end
do return v1933 end

end
return R.None
end end
error("no matching clause for proj_cache_root") end)
v1558["proj_cache_root"] = v1606
v1607 = R.fn("proj_repo_url",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo"},false,false) then
local v1935 = R.patternArg(A,K,0,"repo")

do
if R.call(v1559,v1935,"github.com/") then
do return R.bin("+","https://",v1935) end
end
if (R.call(v1559,v1935,"https://") or R.call(v1559,v1935,"file:///")) then
do return v1935 end
end
R.call(v293["fail"],R.bin("+","unsupported module URL ",v1935))
do return "" end

end
return R.None
end end
error("no matching clause for proj_repo_url") end)
v1558["proj_repo_url"] = v1607
v1608 = R.fn("proj_valid_version",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"version"},false,false) then
local v1936 = R.patternArg(A,K,0,"version")

do
if (R.bin("<",R.call(P["len"],v1936),R.num("2")) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1936,R.num("1")),R.num("118"))) then
do return false end
end
local v1937 = R.num("2")
local v1938 = false
while R.bin("<=",v1937,R.call(P["len"],v1936)) do
local v1939 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1936,v1937)
if (R.bin(">=",v1939,R.num("48")) and R.bin("<=",v1939,R.num("57"))) then
v1938 = R.assign(v1938,true)
elseif (not (((((R.bin(">=",v1939,R.num("65")) and R.bin("<=",v1939,R.num("90"))) or (R.bin(">=",v1939,R.num("97")) and R.bin("<=",v1939,R.num("122")))) or R.bin("==",v1939,R.num("46"))) or R.bin("==",v1939,R.num("45"))) or R.bin("==",v1939,R.num("43")))) then
do return false end
end
v1937 = R.assign(v1937,R.bin("+",v1937,R.num("1")))
end
do return v1938 end

end
return R.None
end end
error("no matching clause for proj_valid_version") end)
v1558["proj_valid_version"] = v1608
v1609 = R.fn("proj_clean_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir"},false,false) then
local v1940 = R.patternArg(A,K,0,"dir")

do
for v1941 in R.iter(R.call(R["list_dir"],v1940)) do
if true then
local v1942 = v1941

local v1943 = R.bin("+",R.bin("+",v1940,"/"),v1942)
if R.call(v1597,v1942) then
R.call(R["remove_tree"],v1943)
else
local v1944 = R.call(P["read_file"],v1943)
if R.call(P["is_err"],v1944) then
R.call(v1609,v1943)
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_clean_ignored") end)
v1558["proj_clean_ignored"] = v1609
v1610 = R.fn("proj_run",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"cmd","what"},false,false) then
local v1945 = R.patternArg(A,K,0,"cmd")
local v1946 = R.patternArg(A,K,1,"what")

do
local v1947 = R.call(R["run_command"],v1945)
if R.bin("!=",R.get(v1947,R.num("0")),R.num("0")) then
R.call(v293["fail"],R.bin("+",R.bin("+",v1946,": "),R.call(v1561,R.get(v1947,R.num("1")))))
end
do return R.call(v1561,R.get(v1947,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_run") end)
v1558["proj_run"] = v1610
v1611 = R.fn("proj_check_cached_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"entry","src","expected"},false,false) then
local v1948 = R.patternArg(A,K,0,"entry")
local v1949 = R.patternArg(A,K,1,"src")
local v1950 = R.patternArg(A,K,2,"expected")

do
local v1951 = R.call(P["read_file"],R.bin("+",v1948,"/sha256"))
if R.call(P["is_err"],v1951) then
R.call(v293["fail"],"corrupt module cache: missing hash")
end
local v1952 = R.call(v1561,R.call(P["unwrap"],v1951))
local v1953 = R.call(v1599,v1949)
if R.bin("!=",v1952,v1953) then
R.call(v293["fail"],"corrupt module cache: hash mismatch")
end
if (R.bin("!=",v1950,"") and R.bin("!=",v1950,v1953)) then
R.call(v293["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v1950),", got "),v1953))
end
do return R.list(v1949,v1953) end

end
return R.None
end end
error("no matching clause for proj_check_cached_module") end)
v1558["proj_check_cached_module"] = v1611
v1612 = R.fn("proj_fetch_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo","version","expected"},false,false) then
local v1954 = R.patternArg(A,K,0,"repo")
local v1955 = R.patternArg(A,K,1,"version")
local v1956 = R.patternArg(A,K,2,"expected")

do
if (not R.call(v1608,v1955)) then
R.call(v293["fail"],R.bin("+","invalid module version ",v1955))
end
local v1957 = R.call(v1607,v1954)
local v1958 = R.call(R["sha256"],R.bin("+",R.bin("+",v1957,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("0"))),v1955))
local v1959 = R.call(v1606)
R.call(R["make_dir"],v1959)
local v1960 = R.bin("+",R.bin("+",v1959,"/"),v1958)
local v1961 = R.bin("+",v1960,"/src")
if R.call(R["path_exists"],v1960) then
do return R.call(v1611,v1960,v1961,v1956) end
end
local v1962 = R.bin("+",R.bin("+",v1959,"/.fetch-"),v1958)
if R.call(R["path_exists"],v1962) then
R.call(R["remove_tree"],v1962)
end
R.call(R["make_dir"],v1962)
local v1963 = R.bin("+",v1962,"/src")
local v1964 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","git -c core.hooksPath=/dev/null clone --quiet --depth 1 --branch ",R.call(R["shell_quote"],v1955))," --single-branch "),R.call(R["shell_quote"],v1957))," "),R.call(R["shell_quote"],v1963))
local v1965 = R.call(R["run_command"],v1964)
if R.bin("!=",R.get(v1965,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v1962)
R.call(v293["fail"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","fetch ",v1954),"@"),v1955),": "),R.call(v1561,R.get(v1965,R.num("1")))))
end
R.call(v1609,v1963)
if R.call(R["path_exists"],R.bin("+",v1963,"/.git")) then
R.call(R["remove_tree"],R.bin("+",v1963,"/.git"))
end
local v1966 = R.call(v1599,v1963)
if (R.bin("!=",v1956,"") and R.bin("!=",v1956,v1966)) then
R.call(R["remove_tree"],v1962)
R.call(v293["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v1956),", got "),v1966))
end
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v1962,"/sha256"),v1966))
local v1967 = R.call(R["run_command"],R.bin("+",R.bin("+",R.bin("+","mv ",R.call(R["shell_quote"],v1962))," "),R.call(R["shell_quote"],v1960)))
if R.bin("!=",R.get(v1967,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v1962)
if R.call(R["path_exists"],v1960) then
do return R.call(v1611,v1960,v1961,v1956) end
end
R.call(v293["fail"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","cannot install module cache ",v1954),"@"),v1955),": "),R.call(v1561,R.get(v1967,R.num("1")))))
end
do return R.list(v1961,v1966) end

end
return R.None
end end
error("no matching clause for proj_fetch_module") end)
v1558["proj_fetch_module"] = v1612
v1613 = R.fn("proj_lock_get_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lock","repo","version"},false,false) then
local v1968 = R.patternArg(A,K,0,"lock")
local v1969 = R.patternArg(A,K,1,"repo")
local v1970 = R.patternArg(A,K,2,"version")

do
if R.bin("==",v1968,"") then
do return "" end
end
local v1971 = R.bin("+",R.bin("+","\"",v1969),"\": {")
local v1972 = R.call(v1564,v1968,v1971)
if R.bin("<",v1972,R.num("0")) then
do return "" end
end
local v1973 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1968,R.bin("+",v1972,R.call(P["len"],v1971)),R.call(P["len"],v1968))
local v1974 = R.bin("+",R.bin("+","\"",v1970),"\": \"")
local v1975 = R.call(v1564,v1973,v1974)
if R.bin("<",v1975,R.num("0")) then
do return "" end
end
local v1976 = R.bin("+",v1975,R.call(P["len"],v1974))
local v1977 = R.call(v1563,v1973,R.num("34"),v1976)
if R.bin("<",v1977,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1973,v1976,R.bin("-",v1977,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_lock_get_hash") end)
v1558["proj_lock_get_hash"] = v1613
v1614 = R.fn("proj_cmp_num_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"a","b"},false,false) then
local v1978 = R.patternArg(A,K,0,"a")
local v1979 = R.patternArg(A,K,1,"b")

do
local v1980 = R.num("1")
while (R.bin("<",v1980,R.call(P["len"],v1978)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1978,v1980),R.num("48"))) do
v1980 = R.assign(v1980,R.bin("+",v1980,R.num("1")))
end
local v1981 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1978,v1980,R.call(P["len"],v1978))
local v1982 = R.num("1")
while (R.bin("<",v1982,R.call(P["len"],v1979)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1979,v1982),R.num("48"))) do
v1982 = R.assign(v1982,R.bin("+",v1982,R.num("1")))
end
local v1983 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1979,v1982,R.call(P["len"],v1979))
if R.bin("!=",R.call(P["len"],v1981),R.call(P["len"],v1983)) then
if R.bin(">",R.call(P["len"],v1981),R.call(P["len"],v1983)) then
do return R.num("1") end
end
do return R.neg(R.num("1")) end
end
if R.bin("==",v1981,v1983) then
do return R.num("0") end
end
if R.bin(">",v1981,v1983) then
do return R.num("1") end
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_cmp_num_text") end)
v1558["proj_cmp_num_text"] = v1614
v1615 = R.fn("proj_version_gt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"a","b"},false,false) then
local v1984 = R.patternArg(A,K,0,"a")
local v1985 = R.patternArg(A,K,1,"b")

do
if R.bin("==",v1985,"") then
do return true end
end
if R.bin("==",v1984,v1985) then
do return false end
end
local v1986 = v1984
if (R.bin(">",R.call(P["len"],v1986),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1986,R.num("1")),R.num("118"))) then
v1986 = R.assign(v1986,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1986,R.num("2"),R.call(P["len"],v1986)))
end
local v1987 = v1985
if (R.bin(">",R.call(P["len"],v1987),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1987,R.num("1")),R.num("118"))) then
v1987 = R.assign(v1987,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1987,R.num("2"),R.call(P["len"],v1987)))
end
local v1988 = R.call(v1616,v1986)
local v1989 = R.call(v1616,v1987)
local v1990 = R.num("0")
while (R.bin("<",v1990,R.call(P["len"],v1988)) or R.bin("<",v1990,R.call(P["len"],v1989))) do
local v1991 = "0"
local v1992 = "0"
if R.bin("<",v1990,R.call(P["len"],v1988)) then
v1991 = R.assign(v1991,R.get(v1988,v1990))
end
if R.bin("<",v1990,R.call(P["len"],v1989)) then
v1992 = R.assign(v1992,R.get(v1989,v1990))
end
local v1993 = R.call(v1614,v1991,v1992)
if R.bin("!=",v1993,R.num("0")) then
do return R.bin(">",v1993,R.num("0")) end
end
v1990 = R.assign(v1990,R.bin("+",v1990,R.num("1")))
end
do return R.bin(">",v1984,v1985) end

end
return R.None
end end
error("no matching clause for proj_version_gt") end)
v1558["proj_version_gt"] = v1615
v1616 = R.fn("pro_split_ver",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1994 = R.patternArg(A,K,0,"s")

do
local v1995 = R.list()
local v1996 = R.num("1")
local v1997 = R.num("1")
while R.bin("<=",v1997,R.call(P["len"],v1994)) do
local v1998 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1994,v1997)
if (R.bin("==",v1998,R.num("46")) or R.bin("==",v1998,R.num("45"))) then
R.call(P["push_back"],v1995,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1994,v1996,R.bin("-",v1997,R.num("1"))))
v1996 = R.assign(v1996,R.bin("+",v1997,R.num("1")))
end
v1997 = R.assign(v1997,R.bin("+",v1997,R.num("1")))
end
if R.bin("<=",v1996,R.call(P["len"],v1994)) then
R.call(P["push_back"],v1995,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1994,v1996,R.call(P["len"],v1994)))
end
do return v1995 end

end
return R.None
end end
error("no matching clause for pro_split_ver") end)
v1558["pro_split_ver"] = v1616
v1617 = R.fn("proj_record_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"hashes","repo","version","h"},false,false) then
local v1999 = R.patternArg(A,K,0,"hashes")
local v2000 = R.patternArg(A,K,1,"repo")
local v2001 = R.patternArg(A,K,2,"version")
local v2002 = R.patternArg(A,K,3,"h")

do
for v2003 in R.iter(v1999) do
if true then
local v2004 = v2003

if R.bin("==",R.get(v2004,R.num("0")),v2000) then
for v2005 in R.iter(R.get(v2004,R.num("1"))) do
if true then
local v2006 = v2005

if R.bin("==",R.get(v2006,R.num("0")),v2001) then
do return R["None"] end
end
end end
R.call(P["push_back"],R.get(v2004,R.num("1")),R.list(v2001,v2002))
do return R["None"] end
end
end end
R.call(P["push_back"],v1999,R.list(v2000,R.list(R.list(v2001,v2002))))
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_hash") end)
v1558["proj_record_hash"] = v1617
v1618 = R.fn("proj_record_selected",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"selected","repo","version"},false,false) then
local v2007 = R.patternArg(A,K,0,"selected")
local v2008 = R.patternArg(A,K,1,"repo")
local v2009 = R.patternArg(A,K,2,"version")

do
local v2010 = R.call(v1603,v2007,v2008)
if R.bin("==",v2010,"") then
R.call(P["push_back"],v2007,R.list(v2008,v2009))
elseif R.call(v1615,v2009,v2010) then
for v2011 in R.iter(v2007) do
if true then
local v2012 = v2011

if R.bin("==",R.get(v2012,R.num("0")),v2008) then
R.set(v2012,R.num("1"),v2009)
end
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_selected") end)
v1558["proj_record_selected"] = v1618
v1619 = R.fn("proj_record_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dirs","repo","dir"},false,false) then
local v2013 = R.patternArg(A,K,0,"dirs")
local v2014 = R.patternArg(A,K,1,"repo")
local v2015 = R.patternArg(A,K,2,"dir")

do
for v2016 in R.iter(v2013) do
if true then
local v2017 = v2016

if R.bin("==",R.get(v2017,R.num("0")),v2014) then
do return R["None"] end
end
end end
R.call(P["push_back"],v2013,R.list(v2014,v2015))
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_dir") end)
v1558["proj_record_dir"] = v1619
v1620 = R.fn("proj_collect_deps",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","local_dirs","selected","hashes","lock_text","locked"},false,false) then
local v2018 = R.patternArg(A,K,0,"root")
local v2019 = R.patternArg(A,K,1,"manifest")
local v2020 = R.patternArg(A,K,2,"local_dirs")
local v2021 = R.patternArg(A,K,3,"selected")
local v2022 = R.patternArg(A,K,4,"hashes")
local v2023 = R.patternArg(A,K,5,"lock_text")
local v2024 = R.patternArg(A,K,6,"locked")

do
local v2025 = R.list()
for v2026 in R.iter(R.get(v2019,R.num("1"))) do
if true then
local v2027 = v2026

R.call(P["push_back"],v2025,v2027)
end end
local v2028 = R.list()
local v2029 = R.list()
local v2030 = R.num("0")
while R.bin("<",v2030,R.call(P["len"],v2025)) do
local v2031 = R.get(v2025,v2030)
local v2032 = R.get(v2031,R.num("0"))
local v2033 = R.get(v2031,R.num("1"))
local v2034 = R.get(v2031,R.num("2"))
local v2035 = R.get(v2031,R.num("3"))
if R.bin("==",v2033,"") then
R.call(v293["fail"],R.bin("+",R.bin("+","dependency ",v2032)," has no git repository"))
end
if R.bin("==",v2034,"") then
R.call(v293["fail"],R.bin("+",R.bin("+","dependency ",v2032)," has no version"))
end
local v2036 = R.bin("+",R.bin("+",v2033,"@"),v2034)
if R.bin("==",R.call(v1603,v2028,v2036),"") then
R.call(P["push_back"],v2028,R.list(v2036,"1"))
local v2037 = ""
if v2024 then
v2037 = R.assign(v2037,R.call(v1613,v2023,v2033,v2034))
if R.bin("==",v2037,"") then
R.call(v293["fail"],R.bin("+",R.bin("+",R.bin("+","simp.lock missing ",v2033),"@"),v2034))
end
end
local v2038 = R.call(v1577,v2020,v2033)
local v2039 = ""
if R.bin("!=",v2038,"") then
v2039 = R.assign(v2039,R.call(v1599,v2038))
if (R.bin("!=",v2037,"") and R.bin("!=",v2037,v2039)) then
R.call(v293["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v2037),", got "),v2039))
end
else
local v2040 = R.call(v1612,v2033,v2034,v2037)
v2038 = R.assign(v2038,R.get(v2040,R.num("0")))
v2039 = R.assign(v2039,R.get(v2040,R.num("1")))
end
R.call(v1619,v2029,v2033,v2038)
R.call(v1618,v2021,v2033,v2034)
R.call(v1617,v2022,v2033,v2034,v2039)
local v2041 = R.call(v1571,v2038)
if R.bin(">",R.call(P["len"],v2041),R.num("0")) then
for v2042 in R.iter(R.get(v2041,R.num("1"))) do
if true then
local v2043 = v2042

R.call(P["push_back"],v2025,v2043)
end end
end
end
v2030 = R.assign(v2030,R.bin("+",v2030,R.num("1")))
end
do return R.list(v2021,v2022,v2029) end

end
return R.None
end end
error("no matching clause for proj_collect_deps") end)
v1558["proj_collect_deps"] = v1620
v1621 = R.fn("proj_build_lock",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","selected","hashes"},false,false) then
local v2044 = R.patternArg(A,K,0,"root")
local v2045 = R.patternArg(A,K,1,"manifest")
local v2046 = R.patternArg(A,K,2,"selected")
local v2047 = R.patternArg(A,K,3,"hashes")

do
local v2048 = R.call(R["sha256"],R.call(v1574,v2044))
local v2049 = R.list()
for v2050 in R.iter(v2046) do
if true then
local v2051 = v2050

R.call(P["push_back"],v2049,R.get(v2051,R.num("0")))
end end
v2049 = R.assign(v2049,R.call(v1596,v2049))
local v2052 = R.list("{","  \"format\": 1,",R.bin("+",R.bin("+","  \"root\": \"",v2048),"\","))
if R.bin("==",R.call(P["len"],v2049),R.num("0")) then
R.call(P["push_back"],v2052,"  \"selected\": {},")
else
R.call(P["push_back"],v2052,"  \"selected\": {")
local v2053 = R.num("0")
while R.bin("<",v2053,R.call(P["len"],v2049)) do
local v2054 = R.get(v2049,v2053)
local v2055 = ","
if R.bin("==",v2053,R.bin("-",R.call(P["len"],v2049),R.num("1"))) then
v2055 = R.assign(v2055,"")
end
R.call(P["push_back"],v2052,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","    \"",v2054),"\": \""),R.call(v1603,v2046,v2054)),"\""),v2055))
v2053 = R.assign(v2053,R.bin("+",v2053,R.num("1")))
end
R.call(P["push_back"],v2052,"  },")
end
local v2056 = R.list()
for v2057 in R.iter(v2047) do
if true then
local v2058 = v2057

R.call(P["push_back"],v2056,R.get(v2058,R.num("0")))
end end
v2056 = R.assign(v2056,R.call(v1596,v2056))
if R.bin("==",R.call(P["len"],v2056),R.num("0")) then
R.call(P["push_back"],v2052,"  \"hashes\": {}")
else
R.call(P["push_back"],v2052,"  \"hashes\": {")
local v2059 = R.num("0")
while R.bin("<",v2059,R.call(P["len"],v2056)) do
local v2060 = R.get(v2056,v2059)
local v2061 = ","
if R.bin("==",v2059,R.bin("-",R.call(P["len"],v2056),R.num("1"))) then
v2061 = R.assign(v2061,"")
end
R.call(P["push_back"],v2052,R.bin("+",R.bin("+","    \"",v2060),"\": {"))
local v2062 = R.list()
for v2063 in R.iter(v2047) do
if true then
local v2064 = v2063

if R.bin("==",R.get(v2064,R.num("0")),v2060) then
for v2065 in R.iter(R.get(v2064,R.num("1"))) do
if true then
local v2066 = v2065

R.call(P["push_back"],v2062,R.get(v2066,R.num("0")))
end end
end
end end
v2062 = R.assign(v2062,R.call(v1596,v2062))
local v2067 = R.num("0")
while R.bin("<",v2067,R.call(P["len"],v2062)) do
local v2068 = R.get(v2062,v2067)
local v2069 = ","
if R.bin("==",v2067,R.bin("-",R.call(P["len"],v2062),R.num("1"))) then
v2069 = R.assign(v2069,"")
end
local v2070 = R.call(v1604,v2047,v2060,v2068)
R.call(P["push_back"],v2052,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","      \"",v2068),"\": \""),v2070),"\""),v2069))
v2067 = R.assign(v2067,R.bin("+",v2067,R.num("1")))
end
R.call(P["push_back"],v2052,R.bin("+","    }",v2061))
v2059 = R.assign(v2059,R.bin("+",v2059,R.num("1")))
end
R.call(P["push_back"],v2052,"  }")
end
R.call(P["push_back"],v2052,"}")
do return R.bin("+",R.call(P["join"],v2052,"\n"),"\n") end

end
return R.None
end end
error("no matching clause for proj_build_lock") end)
v1558["proj_build_lock"] = v1621
v1622 = R.fn("project_sync",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","locked"},false,false) then
local v2071 = R.patternArg(A,K,0,"root")
local v2072 = R.patternArg(A,K,1,"locked")

do
local v2073 = R.call(v1571,v2071)
if R.bin("==",R.call(P["len"],v2073),R.num("0")) then
R.call(v293["fail"],R.bin("+","not a Simp project: ",v2071))
end
local v2074 = R.call(v1579,v2071,v2073)
local v2075 = R.bin("+",v2071,"/simp.lock")
local v2076 = R.call(P["read_file"],v2075)
local v2077 = ""
if (not R.call(P["is_err"],v2076)) then
v2077 = R.assign(v2077,R.call(P["unwrap"],v2076))
end
local v2078 = R.list()
local v2079 = R.list()
local v2080 = R.call(v1620,v2071,v2073,v2074,v2078,v2079,v2077,v2072)
v2078 = R.assign(v2078,R.get(v2080,R.num("0")))
v2079 = R.assign(v2079,R.get(v2080,R.num("1")))
local v2081 = R.call(v1621,v2071,v2073,v2078,v2079)
if v2072 then
if R.bin("==",v2077,"") then
R.call(v293["fail"],"simp.lock is missing")
end
if R.bin("!=",v2077,v2081) then
R.call(v293["fail"],"simp.lock differs from resolved graph")
end
do return R["None"] end
end
if R.bin("!=",v2077,v2081) then
R.call(P["unwrap"],R.call(P["write_file"],v2075,v2081))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_sync") end)
v1558["project_sync"] = v1622
v1623 = R.fn("project_init",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","module"},false,false) then
local v2082 = R.patternArg(A,K,0,"root")
local v2083 = R.patternArg(A,K,1,"module")

do
if R.call(R["path_exists"],R.bin("+",v2082,"/simp.toml")) then
R.call(v293["fail"],R.bin("+","simp.toml already exists in ",v2082))
end
if R.bin("==",v2083,"") then
R.call(v293["fail"],"module path must not be empty")
end
R.call(R["make_dir"],v2082)
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2082,"/simp.toml"),R.bin("+",R.bin("+","module = \"",v2083),"\"\ntarget = \"luajit\"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_init") end)
v1558["project_init"] = v1623
v1624 = R.fn("proj_dep_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","repo","version","kind","entry"},false,false) then
local v2084 = R.patternArg(A,K,0,"alias")
local v2085 = R.patternArg(A,K,1,"repo")
local v2086 = R.patternArg(A,K,2,"version")
local v2087 = R.patternArg(A,K,3,"kind")
local v2088 = R.patternArg(A,K,4,"entry")

do
local v2089 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v2084," = { git = \""),v2085),"\", version = \""),v2086),"\"")
if R.bin("!=",v2087,"") then
v2089 = R.assign(v2089,R.bin("+",R.bin("+",R.bin("+",v2089,", kind = \""),v2087),"\""))
end
if R.bin("!=",v2088,"") then
v2089 = R.assign(v2089,R.bin("+",R.bin("+",R.bin("+",v2089,", entry = \""),v2088),"\""))
end
do return R.bin("+",v2089," }") end

end
return R.None
end end
error("no matching clause for proj_dep_line") end)
v1558["proj_dep_line"] = v1624
v1625 = R.fn("project_add_dependency",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","alias","repo","version","kind","entry"},false,false) then
local v2090 = R.patternArg(A,K,0,"root")
local v2091 = R.patternArg(A,K,1,"alias")
local v2092 = R.patternArg(A,K,2,"repo")
local v2093 = R.patternArg(A,K,3,"version")
local v2094 = R.patternArg(A,K,4,"kind")
local v2095 = R.patternArg(A,K,5,"entry")

do
local v2096 = R.bin("+",v2090,"/simp.toml")
local v2097 = R.call(P["read_file"],v2096)
if R.call(P["is_err"],v2097) then
R.call(v293["fail"],R.bin("+","not a Simp project: ",v2090))
end
local v2098 = R.call(v1562,R.call(P["unwrap"],v2097))
local v2099 = R.call(v1624,v2091,v2092,v2093,v2094,v2095)
local v2100 = R.neg(R.num("1"))
local v2101 = R.call(P["len"],v2098)
local v2102 = R.num("0")
while R.bin("<",v2102,R.call(P["len"],v2098)) do
local v2103 = R.call(v1561,R.get(v2098,v2102))
if (R.bin(">",R.call(P["len"],v2103),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2103,R.num("1"),R.num("1")),"[")) then
local v2104 = R.call(v1563,v2103,R.num("93"),R.num("2"))
local v2105 = ""
if R.bin(">",v2104,R.num("0")) then
v2105 = R.assign(v2105,R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2103,R.num("2"),R.bin("-",v2104,R.num("1")))))
end
if (R.bin(">=",v2100,R.num("0")) and R.bin("==",v2101,R.call(P["len"],v2098))) then
v2101 = R.assign(v2101,v2102)
end
if R.bin("==",v2105,"dependencies") then
v2100 = R.assign(v2100,v2102)
end
end
v2102 = R.assign(v2102,R.bin("+",v2102,R.num("1")))
end
if R.bin("<",v2100,R.num("0")) then
local v2106 = R.list()
for v2107 in R.iter(v2098) do
if true then
local v2108 = v2107

R.call(P["push_back"],v2106,v2108)
end end
if (R.bin(">",R.call(P["len"],v2106),R.num("0")) and R.bin("!=",R.call(v1561,R.get(v2106,R.bin("-",R.call(P["len"],v2106),R.num("1")))),"")) then
R.call(P["push_back"],v2106,"")
end
R.call(P["push_back"],v2106,"[dependencies]")
R.call(P["push_back"],v2106,v2099)
R.call(P["unwrap"],R.call(P["write_file"],v2096,R.bin("+",R.call(P["join"],v2106,"\n"),"\n")))
do return R["None"] end
end
local v2109 = R.neg(R.num("1"))
local v2110 = R.bin("+",v2100,R.num("1"))
while (R.bin("<",v2110,v2101) and R.bin("<",v2109,R.num("0"))) do
local v2111 = R.call(v1561,R.get(v2098,v2110))
if (R.bin(">",R.call(P["len"],v2111),R.num("0")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2111,R.num("1"),R.num("1")),"#")) then
local v2112 = R.call(v1563,v2111,R.num("61"),R.num("1"))
if (R.bin(">",v2112,R.num("0")) and R.bin("==",R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2111,R.num("1"),R.bin("-",v2112,R.num("1")))),v2091)) then
v2109 = R.assign(v2109,v2110)
end
end
v2110 = R.assign(v2110,R.bin("+",v2110,R.num("1")))
end
local v2113 = R.list()
v2102 = R.assign(v2102,R.num("0"))
while R.bin("<",v2102,R.call(P["len"],v2098)) do
if (R.bin("<",v2109,R.num("0")) and R.bin("==",v2102,v2101)) then
R.call(P["push_back"],v2113,v2099)
end
if R.bin("==",v2102,v2109) then
R.call(P["push_back"],v2113,v2099)
else
R.call(P["push_back"],v2113,R.get(v2098,v2102))
end
v2102 = R.assign(v2102,R.bin("+",v2102,R.num("1")))
end
if (R.bin("<",v2109,R.num("0")) and R.bin("==",v2101,R.call(P["len"],v2098))) then
R.call(P["push_back"],v2113,v2099)
end
R.call(P["unwrap"],R.call(P["write_file"],v2096,R.bin("+",R.call(P["join"],v2113,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_add_dependency") end)
v1558["project_add_dependency"] = v1625
v1626 = R.fn("proj_collect_use_roots",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","used"},false,false) then
local v2114 = R.patternArg(A,K,0,"dir")
local v2115 = R.patternArg(A,K,1,"used")

do
for v2116 in R.iter(R.call(R["list_dir"],v2114)) do
if true then
local v2117 = v2116

local v2118 = R.bin("+",R.bin("+",v2114,"/"),v2117)
local v2119 = R.call(P["read_file"],v2118)
if R.call(P["is_err"],v2119) then
R.call(v1626,v2118,v2115)
elseif ((R.call(v1559,v2117,"") and R.bin(">=",R.call(P["len"],v2117),R.num("5"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2117,R.bin("-",R.call(P["len"],v2117),R.num("4")),R.call(P["len"],v2117)),".simp")) then
for v2120 in R.iter(R.call(v1562,R.call(P["unwrap"],v2119))) do
if true then
local v2121 = v2120

local v2122 = R.call(v1561,v2121)
if R.call(v1559,v2122,"use ") then
local v2123 = R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2122,R.num("5"),R.call(P["len"],v2122)))
local v2124 = R.num("1")
while (R.bin("<=",v2124,R.call(P["len"],v2123)) and ((((R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2123,v2124),R.num("48")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2123,v2124),R.num("57"))) or (R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2123,v2124),R.num("65")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2123,v2124),R.num("90")))) or (R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2123,v2124),R.num("97")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2123,v2124),R.num("122")))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2123,v2124),R.num("95")))) do
v2124 = R.assign(v2124,R.bin("+",v2124,R.num("1")))
end
local v2125 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2123,R.num("1"),R.bin("-",v2124,R.num("1")))
if (R.bin("!=",v2125,"") and (not R.call(v1560,v2115,v2125))) then
R.call(P["push_back"],v2115,v2125)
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
v1558["proj_collect_use_roots"] = v1626
v1627 = R.fn("project_tidy",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2126 = R.patternArg(A,K,0,"root")

do
local v2127 = R.call(v1571,v2126)
if R.bin("==",R.call(P["len"],v2127),R.num("0")) then
R.call(v293["fail"],R.bin("+","not a Simp project: ",v2126))
end
local v2128 = R.list()
R.call(v1626,R.bin("+",v2126,"/src"),v2128)
local v2129 = R.bin("+",v2126,"/simp.toml")
local v2130 = R.call(P["read_file"],v2129)
if R.call(P["is_err"],v2130) then
do return R["None"] end
end
local v2131 = R.call(v1562,R.call(P["unwrap"],v2130))
local v2132 = R.list()
local v2133 = false
for v2134 in R.iter(v2131) do
if true then
local v2135 = v2134

local v2136 = R.call(v1561,v2135)
if (R.bin(">",R.call(P["len"],v2136),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2136,R.num("1"),R.num("1")),"[")) then
local v2137 = R.call(v1563,v2136,R.num("93"),R.num("2"))
local v2138 = ""
if R.bin(">",v2137,R.num("0")) then
v2138 = R.assign(v2138,R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2136,R.num("2"),R.bin("-",v2137,R.num("1")))))
end
v2133 = R.assign(v2133,R.bin("==",v2138,"dependencies"))
R.call(P["push_back"],v2132,v2135)
elseif ((v2133 and R.bin(">",R.call(P["len"],v2136),R.num("0"))) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2136,R.num("1"),R.num("1")),"#")) then
local v2139 = R.call(v1563,v2136,R.num("61"),R.num("1"))
if R.bin(">",v2139,R.num("0")) then
local v2140 = R.call(v1561,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2136,R.num("1"),R.bin("-",v2139,R.num("1"))))
if R.call(v1560,v2128,v2140) then
R.call(P["push_back"],v2132,v2135)
end
else
do local unused = R["None"] end
end
else
R.call(P["push_back"],v2132,v2135)
end
end end
R.call(P["unwrap"],R.call(P["write_file"],v2129,R.bin("+",R.call(P["join"],v2132,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_tidy") end)
v1558["project_tidy"] = v1627
v1628 = R.fn("project_vendor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2141 = R.patternArg(A,K,0,"root")

do
R.call(v1622,v2141,true)
local v2142 = R.call(v1571,v2141)
local v2143 = R.call(v1579,v2141,v2142)
local v2144 = R.call(P["unwrap"],R.call(P["read_file"],R.bin("+",v2141,"/simp.lock")))
local v2145 = R.list()
local v2146 = R.list()
local v2147 = R.call(v1620,v2141,v2142,v2143,v2145,v2146,v2144,true)
v2145 = R.assign(v2145,R.get(v2147,R.num("0")))
local v2148 = R.get(v2147,R.num("2"))
local v2149 = R.bin("+",v2141,"/vendor")
if R.call(R["path_exists"],v2149) then
R.call(v293["fail"],R.bin("+","refusing to overwrite existing ",v2149))
end
R.call(R["make_dir"],v2149)
local v2150 = R.list("[packages]")
for v2151 in R.iter(v2145) do
if true then
local v2152 = v2151

local v2153 = R.get(v2152,R.num("0"))
local v2154 = R.get(v2152,R.num("1"))
local v2155 = R.call(v1603,v2148,v2153)
if R.bin("==",v2155,"") then
R.call(v293["fail"],R.bin("+","missing resolved directory for ",v2153))
end
local v2156 = R.call(R["sha256"],v2153)
R.call(v1602,v2155,R.bin("+",R.bin("+",v2149,"/"),v2156))
R.call(P["push_back"],v2150,R.bin("+",R.bin("+","[packages.\"",v2153),"\"]"))
R.call(P["push_back"],v2150,R.bin("+",R.bin("+","dir = \"",v2156),"\""))
R.call(P["push_back"],v2150,R.bin("+",R.bin("+","version = \"",v2154),"\""))
local v2157 = R.list()
R.call(v1601,v2155,"",v2157)
R.call(P["push_back"],v2150,R.bin("+",R.bin("+","[packages.\"",v2153),"\".files]"))
for v2158 in R.iter(v2157) do
if true then
local v2159 = v2158

R.call(P["push_back"],v2150,R.bin("+",R.bin("+",R.bin("+",R.bin("+","\"",R.get(v2159,R.num("0"))),"\" = '"),R.get(v2159,R.num("1"))),"'"))
end end
end end
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2149,"/index.toml"),R.bin("+",R.call(P["join"],v2150,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_vendor") end)
v1558["project_vendor"] = v1628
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
local v2160 = R.patternArg(A,K,0,"src")
local v2161 = R.patternArg(A,K,1,"ctx")

do
local v2162 = R.list(v2160)
for v2163 in R.iter(R.get(v2161,R.num("3"))) do
if true then
local v2164 = v2163

if R.bin(">",R.call(P["len"],v2164),R.num("2")) then
R.call(P["push_back"],v2162,R.get(v2164,R.num("2")))
end
end end
if R.bin(">",R.call(P["len"],v2161),R.num("15")) then
for v2165 in R.iter(R.get(v2161,R.num("15"))) do
if true then
local v2166 = v2165

R.call(P["push_back"],v2162,v2166)
end end
end
do return R.call(v1558["proj_hash_text"],R.call(P["join"],v2162,"\n")) end

end
return R.None
end end
error("no matching clause for ctx_digest") end)
v3 = R.fn("build_cache_read",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output","digest"},false,false) then
local v2167 = R.patternArg(A,K,0,"root")
local v2168 = R.patternArg(A,K,1,"output")
local v2169 = R.patternArg(A,K,2,"digest")

do
local v2170 = R.call(P["read_file"],R.bin("+",v2167,"/.simp/cache/build.json"))
if R.call(P["is_err"],v2170) then
do return false end
end
local v2171 = R.bin("+",R.bin("+",R.bin("+",v2169,"\n"),v2168),"\n")
do return (R.bin("==",R.call(P["unwrap"],v2170),v2171) and R.call(R["path_exists"],v2168)) end

end
return R.None
end end
error("no matching clause for build_cache_read") end)
v4 = R.fn("build_cache_write",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output","digest"},false,false) then
local v2172 = R.patternArg(A,K,0,"root")
local v2173 = R.patternArg(A,K,1,"output")
local v2174 = R.patternArg(A,K,2,"digest")

do
R.call(R["make_dir"],R.bin("+",v2172,"/.simp/cache"))
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2172,"/.simp/cache/build.json"),R.bin("+",R.bin("+",R.bin("+",v2174,"\n"),v2173),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for build_cache_write") end)
v5 = R.fn("abort_parse_errors",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
if R.bin(">",R.call(v293["parser_error_count"]),R.num("0")) then
R.call(v293["print_parser_diagnostics"])
R.call(P["exit"],R.num("1"))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for abort_parse_errors") end)
v6 = R.fn("is_simp_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v2175 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">=",R.call(P["len"],v2175),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2175,R.bin("-",R.call(P["len"],v2175),R.num("4")),R.call(P["len"],v2175)),".simp")) end

end
return R.None
end end
error("no matching clause for is_simp_file") end)
v7 = R.fn("collect_simp_files",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","out"},false,false) then
local v2176 = R.patternArg(A,K,0,"dir")
local v2177 = R.patternArg(A,K,1,"out")

do
for v2178 in R.iter(R.call(R["list_dir"],v2176)) do
if true then
local v2179 = v2178

if (((((R.bin("!=",v2179,"packages") and R.bin("!=",v2179,"vendor")) and R.bin("!=",v2179,"target")) and R.bin("!=",v2179,"node_modules")) and R.bin("!=",v2179,".git")) and R.bin("!=",v2179,".simp")) then
local v2180 = R.bin("+",R.bin("+",v2176,"/"),v2179)
local v2181 = R.call(P["read_file"],v2180)
if R.call(P["is_err"],v2181) then
R.call(v7,v2180,v2177)
elseif R.call(v6,v2179) then
if (not R.call(v8,v2177,v2180)) then
R.call(P["push_back"],v2177,v2180)
end
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_simp_files") end)
v8 = R.fn("proj_name_in_list_main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v2182 = R.patternArg(A,K,0,"items")
local v2183 = R.patternArg(A,K,1,"want")

do
for v2184 in R.iter(v2182) do
if true then
local v2185 = v2184

if R.bin("==",v2185,v2183) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for proj_name_in_list_main") end)
v9 = R.fn("parse_all_sources",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"files"},false,false) then
local v2186 = R.patternArg(A,K,0,"files")

do
for v2187 in R.iter(v2186) do
if true then
local v2188 = v2187

local v2189 = R.call(P["read_file"],v2188)
if R.call(P["is_err"],v2189) then
R.call(v293["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2188),": "),R.call(R["str"],R.call(P["unwrap_err"],v2189))))
end
R.call(v641["set_lex_file"],v2188)
R.call(v293["set_source_file"],v2188)
local v2190 = R.call(v641["lex"],R.call(P["unwrap"],v2189))
local v2191 = R.list(v2190,R.num("0"),false,R.list())
R.call(v293["parse_program"],v2191)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_all_sources") end)
v10 = R.fn("compile_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v2192 = R.patternArg(A,K,0,"input")
local v2193 = R.patternArg(A,K,1,"output")

do
R.call(v293["parser_clear"])
local v2194 = R.call(P["read_file"],v2192)
if R.call(P["is_err"],v2194) then
R.call(v293["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2192),": "),R.call(R["str"],R.call(P["unwrap_err"],v2194))))
end
local v2195 = R.call(P["unwrap"],v2194)
R.call(v641["set_lex_file"],v2192)
R.call(v293["set_source_file"],v2192)
local v2196 = R.call(v641["lex"],v2195)
local v2197 = R.list(v2196,R.num("0"),false,R.list())
local v2198 = R.call(v293["parse_program"],v2197)
R.call(v5)
local v2199 = R.call(v1)
R.call(v723["resolve_uses"],v2198,R.call(P["path_dirname"],v2192),v2199)
R.call(v5)
local v2200 = R.call(v911["gen_program"],v2198,v2199)
R.call(P["unwrap"],R.call(P["write_file"],v2193,R.bin("+",R.bin("+",R.bin("+",R.call(v1556["runtime_bundle"]),"\n"),v2200),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_file") end)
v11 = R.fn("compile_project",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output"},false,false) then
local v2201 = R.patternArg(A,K,0,"root")
local v2202 = R.patternArg(A,K,1,"output")

do
R.call(v293["parser_clear"])
local v2203 = R.call(v1558["project_manifest"],v2201)
if R.bin("==",R.call(P["len"],v2203),R.num("0")) then
R.call(v293["fail"],R.bin("+","not a Simp project: ",v2201))
end
local v2204 = R.call(v1558["project_entry_source"],v2201)
local v2205 = R.bin("+",v2201,"/src/main.simp")
if (not R.call(R["path_exists"],v2205)) then
v2205 = R.assign(v2205,R.bin("+",v2201,"/src/lib.simp"))
end
R.call(v641["set_lex_file"],v2205)
R.call(v293["set_source_file"],v2205)
local v2206 = R.call(v641["lex"],v2204)
local v2207 = R.list(v2206,R.num("0"),false,R.list())
local v2208 = R.call(v293["parse_program"],v2207)
local v2209 = R.call(v1)
R.call(v1558["project_load_packages"],v2201,v2203,v2209)
R.call(v723["resolve_uses"],v2208,R.bin("+",v2201,"/src"),v2209)
R.call(v5)
local v2210 = R.call(v2,v2204,v2209)
if R.call(v3,v2201,v2202,v2210) then
do return R["None"] end
end
local v2211 = R.call(v911["gen_program"],v2208,v2209)
R.call(P["unwrap"],R.call(P["write_file"],v2202,R.bin("+",R.bin("+",R.bin("+",R.call(v1556["runtime_bundle"]),"\n"),v2211),"\n")))
R.call(v4,v2201,v2202,v2210)
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_project") end)
v12 = R.fn("compile_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v2212 = R.patternArg(A,K,0,"input")
local v2213 = R.patternArg(A,K,1,"output")

do
if R.call(v1558["project_is_dir"],v2212) then
R.call(v11,v2212,v2213)
else
R.call(v10,v2212,v2213)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_input") end)
v13 = R.fn("output_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2214 = R.patternArg(A,K,0,"input")

do
if (R.bin(">=",R.call(P["len"],v2214),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2214,R.bin("-",R.call(P["len"],v2214),R.num("4")),R.call(P["len"],v2214)),".simp")) then
do return R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2214,R.num("1"),R.bin("-",R.call(P["len"],v2214),R.num("5"))),".lua") end
end
if R.call(v1558["project_is_dir"],v2214) then
do return R.bin("+",v2214,"/main.lua") end
end
do return R.bin("+",v2214,".lua") end

end
return R.None
end end
error("no matching clause for output_name") end)
v14 = R.fn("check_project_syntax",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v2215 = R.patternArg(A,K,0,"root")
local v2216 = R.patternArg(A,K,1,"manifest")

do
local v2217 = R.list()
if R.call(R["path_exists"],R.bin("+",v2215,"/src")) then
R.call(v7,R.bin("+",v2215,"/src"),v2217)
end
if R.call(R["path_exists"],R.bin("+",v2215,"/lib.simp")) then
if (not R.call(v8,v2217,R.bin("+",v2215,"/lib.simp"))) then
R.call(P["push_back"],v2217,R.bin("+",v2215,"/lib.simp"))
end
end
for v2218 in R.iter(R.get(v2216,R.num("3"))) do
if true then
local v2219 = v2218

local v2220 = R.bin("+",R.bin("+",v2215,"/"),v2219)
if R.call(R["path_exists"],R.bin("+",v2220,"/src")) then
R.call(v7,R.bin("+",v2220,"/src"),v2217)
end
end end
for v2221 in R.iter(R.get(v2216,R.num("2"))) do
if true then
local v2222 = v2221

local v2223 = R.bin("+",R.bin("+",v2215,"/"),R.get(v2222,R.num("1")))
if R.call(R["path_exists"],R.bin("+",v2223,"/src")) then
R.call(v7,R.bin("+",v2223,"/src"),v2217)
end
end end
R.call(v9,v2217)
R.call(v5)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_project_syntax") end)
v15 = R.fn("check_project_semantics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v2224 = R.patternArg(A,K,0,"root")
local v2225 = R.patternArg(A,K,1,"manifest")

do
R.call(v293["parser_clear"])
local v2226 = R.call(v1558["project_entry_source"],v2224)
local v2227 = R.bin("+",v2224,"/src/main.simp")
if (not R.call(R["path_exists"],v2227)) then
v2227 = R.assign(v2227,R.bin("+",v2224,"/src/lib.simp"))
end
R.call(v641["set_lex_file"],v2227)
R.call(v293["set_source_file"],v2227)
local v2228 = R.call(v641["lex"],v2226)
local v2229 = R.list(v2228,R.num("0"),false,R.list())
local v2230 = R.call(v293["parse_program"],v2229)
local v2231 = R.call(v1)
R.call(v1558["project_load_packages"],v2224,v2225,v2231)
R.call(v723["resolve_uses"],v2230,R.bin("+",v2224,"/src"),v2231)
R.call(v5)
R.call(v911["gen_program"],v2230,v2231)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_project_semantics") end)
v16 = R.fn("check_single_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2232 = R.patternArg(A,K,0,"input")

do
R.call(v293["parser_clear"])
R.call(v9,R.list(v2232))
R.call(v5)
R.call(v293["parser_clear"])
local v2233 = R.call(P["read_file"],v2232)
if R.call(P["is_err"],v2233) then
R.call(v293["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2232),": "),R.call(R["str"],R.call(P["unwrap_err"],v2233))))
end
R.call(v641["set_lex_file"],v2232)
R.call(v293["set_source_file"],v2232)
local v2234 = R.call(v641["lex"],R.call(P["unwrap"],v2233))
local v2235 = R.list(v2234,R.num("0"),false,R.list())
local v2236 = R.call(v293["parse_program"],v2235)
local v2237 = R.call(v1)
R.call(v723["resolve_uses"],v2236,R.call(P["path_dirname"],v2232),v2237)
R.call(v5)
R.call(v911["gen_program"],v2236,v2237)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_single_file") end)
v17 = R.fn("check_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2238 = R.patternArg(A,K,0,"input")

do
if R.call(v1558["project_is_dir"],v2238) then
local v2239 = R.call(v1558["project_manifest"],v2238)
R.call(v293["parser_clear"])
R.call(v14,v2238,v2239)
R.call(v15,v2238,v2239)
else
local v2240 = R.call(P["path_dirname"],v2238)
if R.bin("==",R.call(P["path_basename"],v2240),"src") then
local v2241 = R.call(P["path_dirname"],v2240)
if R.call(v1558["project_is_dir"],v2241) then
local v2242 = R.call(v1558["project_manifest"],v2241)
R.call(v293["parser_clear"])
R.call(v14,v2241,v2242)
R.call(v15,v2241,v2242)
do return R["None"] end
end
end
R.call(v16,v2238)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_input") end)
v18 = R.fn("run_build_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v2243 = R.patternArg(A,K,0,"args")

do
local v2244 = ""
local v2245 = R.list()
local v2246 = R.num("0")
while R.bin("<",v2246,R.call(P["len"],v2243)) do
local v2247 = R.get(v2243,v2246)
if (R.bin("==",v2247,"-o") or R.bin("==",v2247,"--output")) then
if R.bin(">=",R.bin("+",v2246,R.num("1")),R.call(P["len"],v2243)) then
R.call(v293["fail"],R.bin("+","missing output path after ",v2247))
end
v2244 = R.assign(v2244,R.get(v2243,R.bin("+",v2246,R.num("1"))))
v2246 = R.assign(v2246,R.bin("+",v2246,R.num("2")))
elseif (R.bin("==",v2247,"--bundle") or R.bin("==",v2247,"--locked")) then
v2246 = R.assign(v2246,R.bin("+",v2246,R.num("1")))
elseif (R.bin(">",R.call(P["len"],v2247),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2247,R.num("1"),R.num("2")),"--")) then
v2246 = R.assign(v2246,R.bin("+",v2246,R.num("1")))
else
R.call(P["push_back"],v2245,v2247)
v2246 = R.assign(v2246,R.bin("+",v2246,R.num("1")))
end
end
local v2248 = "."
if R.bin(">",R.call(P["len"],v2245),R.num("1")) then
R.call(v293["fail"],"usage: simpc build [--bundle] [-o OUTPUT] [INPUT]")
end
if R.bin("==",R.call(P["len"],v2245),R.num("1")) then
v2248 = R.assign(v2248,R.get(v2245,R.num("0")))
end
if R.bin("==",v2244,"") then
v2244 = R.assign(v2244,R.call(v13,v2248))
end
R.call(v12,v2248,v2244)
do return R["None"] end

end
return R.None
end end
error("no matching clause for run_build_cli") end)
v19 = R.fn("split_at_version",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"spec"},false,false) then
local v2249 = R.patternArg(A,K,0,"spec")

do
local v2250 = R.call(P["len"],v2249)
while (R.bin(">=",v2250,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2249,v2250),R.num("64"))) do
v2250 = R.assign(v2250,R.bin("-",v2250,R.num("1")))
end
if (R.bin("<=",v2250,R.num("1")) or R.bin("==",v2250,R.call(P["len"],v2249))) then
R.call(v293["fail"],"expected REPO@v1.2.3")
end
do return R.list(R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2249,R.num("1"),R.bin("-",v2250,R.num("1"))),R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2249,R.bin("+",v2250,R.num("1")),R.call(P["len"],v2249))) end

end
return R.None
end end
error("no matching clause for split_at_version") end)
v20 = R.fn("repo_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo"},false,false) then
local v2251 = R.patternArg(A,K,0,"repo")

do
local v2252 = R.call(P["len"],v2251)
while (R.bin(">=",v2252,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2251,v2252),R.num("47"))) do
v2252 = R.assign(v2252,R.bin("-",v2252,R.num("1")))
end
local v2253 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2251,R.bin("+",v2252,R.num("1")),R.call(P["len"],v2251))
if (R.bin(">=",R.call(P["len"],v2253),R.num("4")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2253,R.bin("-",R.call(P["len"],v2253),R.num("3")),R.call(P["len"],v2253)),".git")) then
v2253 = R.assign(v2253,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2253,R.num("1"),R.bin("-",R.call(P["len"],v2253),R.num("4"))))
end
if R.bin("==",R.call(P["len"],v2253),R.num("0")) then
R.call(v293["fail"],"cannot derive dependency alias")
end
local v2254 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2253,R.num("1"))
if (R.bin(">=",v2254,R.num("97")) and R.bin("<=",v2254,R.num("122"))) then
v2253 = R.assign(v2253,R.bin("+",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.bin("-",v2254,R.num("32"))),R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2253,R.num("2"),R.call(P["len"],v2253))))
end
do return v2253 end

end
return R.None
end end
error("no matching clause for repo_alias") end)
v21 = R.fn("run_add_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v2255 = R.patternArg(A,K,0,"args")

do
local v2256 = ""
local v2257 = ""
local v2258 = ""
local v2259 = R.list()
local v2260 = R.num("0")
while R.bin("<",v2260,R.call(P["len"],v2255)) do
local v2261 = R.get(v2255,v2260)
if (R.bin("==",v2261,"--kind") or R.bin("==",v2261,"--entry")) then
if R.bin(">=",R.bin("+",v2260,R.num("1")),R.call(P["len"],v2255)) then
R.call(v293["fail"],R.bin("+","missing value after ",v2261))
end
if R.bin("==",v2261,"--kind") then
v2257 = R.assign(v2257,R.get(v2255,R.bin("+",v2260,R.num("1"))))
else
v2258 = R.assign(v2258,R.get(v2255,R.bin("+",v2260,R.num("1"))))
end
v2260 = R.assign(v2260,R.bin("+",v2260,R.num("2")))
elseif (R.bin(">",R.call(P["len"],v2261),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2261,R.num("1"),R.num("2")),"--")) then
v2260 = R.assign(v2260,R.bin("+",v2260,R.num("1")))
else
R.call(P["push_back"],v2259,v2261)
v2260 = R.assign(v2260,R.bin("+",v2260,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v2259),R.num("1")) then
local v2262 = R.call(v19,R.get(v2259,R.num("0")))
v2256 = R.assign(v2256,R.call(v20,R.get(v2262,R.num("0"))))
R.call(v1558["project_add_dependency"],".",v2256,R.get(v2262,R.num("0")),R.get(v2262,R.num("1")),v2257,v2258)
elseif R.bin("==",R.call(P["len"],v2259),R.num("2")) then
local v2263 = R.call(v19,R.get(v2259,R.num("1")))
R.call(v1558["project_add_dependency"],".",R.get(v2259,R.num("0")),R.get(v2263,R.num("0")),R.get(v2263,R.num("1")),v2257,v2258)
else
R.call(v293["fail"],"usage: simpc add [--kind KIND] [--entry FILE] [Alias] REPO@v1.2.3")
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for run_add_cli") end)
v22 = R.fn("main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v2264 = R.call(P["cli_args"])
if R.bin("==",R.call(P["len"],v2264),R.num("0")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua | simpc build [-o OUTPUT] [INPUT] | simpc check [INPUT] | simpc init/sync/tidy/add/vendor")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
if R.bin("==",R.get(v2264,R.num("0")),"build") then
R.call(v18,R.dot(v2264,"slice",P["slice"],R.num("1"),R.call(P["len"],v2264)))
do return R["None"] end
end
if R.bin("==",R.get(v2264,R.num("0")),"check") then
local v2265 = "."
if R.bin(">",R.call(P["len"],v2264),R.num("1")) then
v2265 = R.assign(v2265,R.get(v2264,R.num("1")))
end
R.call(v17,v2265)
do return R["None"] end
end
if R.bin("==",R.get(v2264,R.num("0")),"init") then
if R.bin("!=",R.call(P["len"],v2264),R.num("2")) then
R.call(v293["fail"],"usage: simpc init MODULE")
end
R.call(v1558["project_init"],".",R.get(v2264,R.num("1")))
do return R["None"] end
end
if R.bin("==",R.get(v2264,R.num("0")),"sync") then
local v2266 = false
if (R.bin(">",R.call(P["len"],v2264),R.num("1")) and R.bin("==",R.get(v2264,R.num("1")),"--locked")) then
v2266 = R.assign(v2266,true)
end
R.call(v1558["project_sync"],".",v2266)
do return R["None"] end
end
if R.bin("==",R.get(v2264,R.num("0")),"tidy") then
R.call(v1558["project_tidy"],".")
do return R["None"] end
end
if R.bin("==",R.get(v2264,R.num("0")),"add") then
R.call(v21,R.dot(v2264,"slice",P["slice"],R.num("1"),R.call(P["len"],v2264)))
do return R["None"] end
end
if R.bin("==",R.get(v2264,R.num("0")),"vendor") then
R.call(v1558["project_vendor"],".")
do return R["None"] end
end
if R.bin("==",R.get(v2264,R.num("0")),"-o") then
if R.bin("<",R.call(P["len"],v2264),R.num("3")) then
R.call(v293["fail"],"usage: simpc -o OUTPUT INPUT")
end
R.call(v12,R.get(v2264,R.num("2")),R.get(v2264,R.num("1")))
do return R["None"] end
end
if R.bin("<",R.call(P["len"],v2264),R.num("2")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
R.call(v12,R.get(v2264,R.num("0")),R.get(v2264,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for main") end)
R.call(v22)

end
