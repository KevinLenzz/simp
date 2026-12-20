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
if R.bin("==",v28,R.num("34")) then
local v31 = R.bin("+",v27,R.num("1"))
while R.bin("<=",v31,v26) do
local v32 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v31)
if R.bin("==",v32,R.num("92")) then
v31 = R.assign(v31,R.bin("+",v31,R.num("2")))
elseif R.bin("==",v32,R.num("34")) then
v31 = R.assign(v31,R.bin("+",v31,R.num("1")))
break
else
v31 = R.assign(v31,R.bin("+",v31,R.num("1")))
end
end
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("-",v31,R.num("1")))))
R.set(v24,R.num("1"),v31)
do return R["None"] end
end
if R.bin("==",v28,R.num("96")) then
local v33 = R.bin("+",v27,R.num("1"))
while (R.bin("<=",v33,v26) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v33),R.num("96"))) do
v33 = R.assign(v33,R.bin("+",v33,R.num("1")))
end
v33 = R.assign(v33,R.bin("+",v33,R.num("1")))
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("-",v33,R.num("1")))))
R.set(v24,R.num("1"),v33)
do return R["None"] end
end
if R.call(v4,v28) then
local v34 = v27
while (R.bin("<=",v34,v26) and R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v34))) do
v34 = R.assign(v34,R.bin("+",v34,R.num("1")))
end
if ((R.bin("<=",R.bin("+",v34,R.num("1")),v26) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v34),R.num("46"))) and R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,R.bin("+",v34,R.num("1"))))) then
v34 = R.assign(v34,R.bin("+",v34,R.num("1")))
while (R.bin("<=",v34,v26) and R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v34))) do
v34 = R.assign(v34,R.bin("+",v34,R.num("1")))
end
end
if (R.bin("<=",v34,v26) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v34),R.num("101")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v34),R.num("69")))) then
local v35 = R.bin("+",v34,R.num("1"))
if (R.bin("<=",v35,v26) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v35),R.num("43")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v35),R.num("45")))) then
v35 = R.assign(v35,R.bin("+",v35,R.num("1")))
end
if (R.bin("<=",v35,v26) and R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v35))) then
v34 = R.assign(v34,v35)
while (R.bin("<=",v34,v26) and R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v34))) do
v34 = R.assign(v34,R.bin("+",v34,R.num("1")))
end
end
end
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("num",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("-",v34,R.num("1")))))
R.set(v24,R.num("1"),v34)
do return R["None"] end
end
if ((R.bin("==",v28,R.num("64")) and R.bin("<=",R.bin("+",v27,R.num("1")),v26)) and R.call(v2,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,R.bin("+",v27,R.num("1"))))) then
local v36 = R.bin("+",v27,R.num("1"))
while (R.bin("<=",v36,v26) and (R.call(v2,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v36)) or R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v36)))) do
v36 = R.assign(v36,R.bin("+",v36,R.num("1")))
end
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("atom",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("-",v36,R.num("1")))))
R.set(v24,R.num("1"),v36)
do return R["None"] end
end
if R.call(v2,v28) then
local v37 = v27
while (R.bin("<=",v37,v26) and (R.call(v2,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v37)) or R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v25,v37)))) do
v37 = R.assign(v37,R.bin("+",v37,R.num("1")))
end
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("-",v37,R.num("1")))))
R.set(v24,R.num("1"),v37)
do return R["None"] end
end
local v38 = ""
if R.bin("<=",R.bin("+",v27,R.num("2")),v26) then
v38 = R.assign(v38,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("+",v27,R.num("2"))))
end
if R.bin("==",v38,"...") then
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("op",v38))
R.set(v24,R.num("1"),R.bin("+",v27,R.num("3")))
do return R["None"] end
end
local v39 = ""
if R.bin("<=",R.bin("+",v27,R.num("1")),v26) then
v39 = R.assign(v39,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,R.bin("+",v27,R.num("1"))))
end
if ((((((((((((((R.bin("==",v39,":=") or R.bin("==",v39,"=>")) or R.bin("==",v39,"==")) or R.bin("==",v39,"!=")) or R.bin("==",v39,">=")) or R.bin("==",v39,"<=")) or R.bin("==",v39,"&&")) or R.bin("==",v39,"||")) or R.bin("==",v39,"->")) or R.bin("==",v39,"<-")) or R.bin("==",v39,"..")) or R.bin("==",v39,"**")) or R.bin("==",v39,"<>")) or R.bin("==",v39,"::")) or R.bin("==",v39,"\\\\")) then
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("op",v39))
R.set(v24,R.num("1"),R.bin("+",v27,R.num("2")))
do return R["None"] end
end
local v40 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v25,v27,v27)
if ((R.bin("==",v40,"(") or R.bin("==",v40,"[")) or R.bin("==",v40,"{")) then
R.set(v24,R.num("4"),R.bin("+",R.get(v24,R.num("4")),R.num("1")))
elseif ((R.bin("==",v40,")") or R.bin("==",v40,"]")) or R.bin("==",v40,"}")) then
R.set(v24,R.num("4"),R.bin("-",R.get(v24,R.num("4")),R.num("1")))
end
R.call(P["push_back"],R.get(v24,R.num("5")),R.list("op",v40))
R.set(v24,R.num("1"),R.bin("+",v27,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for scan_one") end)
v1["scan_one"] = v23
local v41
v41 = R.fn("lex",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v42 = R.patternArg(A,K,0,"src")

do
local v43 = R.list(v42,R.num("1"),R.call(P["len"],v42),true,R.num("0"),R.list(),R.list(R.num("0")))
while R.bin("<=",R.get(v43,R.num("1")),R.get(v43,R.num("2"))) do
local v44 = R.call(v14,v43)
if (v44 and R.bin("<=",R.get(v43,R.num("1")),R.get(v43,R.num("2")))) then
R.call(v23,v43)
end
end
local v45 = R.get(v43,R.num("5"))
if (R.bin("==",R.call(P["len"],v45),R.num("0")) or R.bin("!=",R.get(R.get(v45,R.bin("-",R.call(P["len"],v45),R.num("1"))),R.num("0")),"nl")) then
R.call(P["push_back"],v45,R.list("nl","\n"))
end
local v46 = R.get(v43,R.num("6"))
while R.bin(">",R.call(P["len"],v46),R.num("1")) do
R.call(P["remove"],v46,R.bin("-",R.call(P["len"],v46),R.num("1")))
R.call(P["push_back"],v45,R.list("dedent",""))
end
R.call(P["push_back"],v45,R.list("eof",""))
do return v45 end

end
return R.None
end end
error("no matching clause for lex") end)
v1["lex"] = v41
local v47 = {__module=true}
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
v48 = R.fn("fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v85 = R.patternArg(A,K,0,"msg")

do
R.call(R["print"],R.bin("+","simpc: ",v85))
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for fail") end)
v47["fail"] = v48
v49 = R.fn("tk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v86 = R.patternArg(A,K,0,"ps")

do
local v87 = R.get(v86,R.num("0"))
local v88 = R.get(v86,R.num("1"))
if R.bin("<",v88,R.call(P["len"],v87)) then
do return R.get(v87,v88) end
end
do return R.list("eof","") end

end
return R.None
end end
error("no matching clause for tk") end)
v47["tk"] = v49
v50 = R.fn("tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v89 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v49,v89),R.num("1")) end

end
return R.None
end end
error("no matching clause for tt") end)
v47["tt"] = v50
v51 = R.fn("tk_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v90 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v49,v90),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk_kind") end)
v47["tk_kind"] = v51
v52 = R.fn("next_tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v91 = R.patternArg(A,K,0,"ps")

do
local v92 = R.get(v91,R.num("0"))
local v93 = R.bin("+",R.get(v91,R.num("1")),R.num("1"))
if R.bin("<",v93,R.call(P["len"],v92)) then
do return R.get(R.get(v92,v93),R.num("1")) end
end
do return "" end

end
return R.None
end end
error("no matching clause for next_tt") end)
v47["next_tt"] = v52
v53 = R.fn("tok_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","offset"},false,false) then
local v94 = R.patternArg(A,K,0,"ps")
local v95 = R.patternArg(A,K,1,"offset")

do
local v96 = R.get(v94,R.num("0"))
local v97 = R.bin("+",R.get(v94,R.num("1")),v95)
if R.bin("<",v97,R.call(P["len"],v96)) then
do return R.get(v96,v97) end
end
do return R.list("eof","") end

end
return R.None
end end
error("no matching clause for tok_at") end)
v47["tok_at"] = v53
v54 = R.fn("adv",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v98 = R.patternArg(A,K,0,"ps")

do
R.set(v98,R.num("1"),R.bin("+",R.get(v98,R.num("1")),R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for adv") end)
v47["adv"] = v54
v55 = R.fn("eat",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v99 = R.patternArg(A,K,0,"ps")
local v100 = R.patternArg(A,K,1,"text")

do
if R.bin("==",R.call(v50,v99),v100) then
R.call(v54,v99)
do return true end
end
do return false end

end
return R.None
end end
error("no matching clause for eat") end)
v47["eat"] = v55
v56 = R.fn("need",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v101 = R.patternArg(A,K,0,"ps")
local v102 = R.patternArg(A,K,1,"text")

do
if (not R.call(v55,v101,v102)) then
R.call(v48,R.bin("+",R.bin("+",R.bin("+","expected ",v102)," got "),R.call(v50,v101)))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for need") end)
v47["need"] = v56
v57 = R.fn("need_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v103 = R.patternArg(A,K,0,"ps")
local v104 = R.patternArg(A,K,1,"kind")

do
if R.bin("!=",R.call(v51,v103),v104) then
R.call(v48,R.bin("+",R.bin("+",R.bin("+","expected ",v104)," token got "),R.call(v51,v103)))
end
R.call(v54,v103)
do return R["None"] end

end
return R.None
end end
error("no matching clause for need_kind") end)
v47["need_kind"] = v57
v58 = R.fn("end_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v105 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v51,v105),"nl") then
R.call(v54,v105)
elseif (R.bin(">",R.call(P["len"],v105),R.num("2")) and R.get(v105,R.num("2"))) then
R.set(v105,R.num("2"),false)
else
R.call(v57,v105,"nl")
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for end_statement") end)
v47["end_statement"] = v58
v59 = R.fn("prec",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"oper"},false,false) then
local v106 = R.patternArg(A,K,0,"oper")

do
if (R.bin("==",v106,"or") or R.bin("==",v106,"||")) then
do return R.num("1") end
end
if (R.bin("==",v106,"and") or R.bin("==",v106,"&&")) then
do return R.num("2") end
end
if (((((R.bin("==",v106,"==") or R.bin("==",v106,"!=")) or R.bin("==",v106,"<")) or R.bin("==",v106,"<=")) or R.bin("==",v106,">")) or R.bin("==",v106,">=")) then
do return R.num("3") end
end
if (R.bin("==",v106,"+") or R.bin("==",v106,"-")) then
do return R.num("4") end
end
if ((R.bin("==",v106,"*") or R.bin("==",v106,"/")) or R.bin("==",v106,"%")) then
do return R.num("5") end
end
do return R.num("0") end

end
return R.None
end end
error("no matching clause for prec") end)
v47["prec"] = v59
v60 = R.fn("parse_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v107 = R.patternArg(A,K,0,"ps")

do
local v108 = R.list()
while R.bin("!=",R.call(v51,v107),"eof") do
if R.bin("==",R.call(v51,v107),"nl") then
R.call(v54,v107)
else
R.call(P["push_back"],v108,R.call(v73,v107))
end
end
do return v108 end

end
return R.None
end end
error("no matching clause for parse_program") end)
v47["parse_program"] = v60
v61 = R.fn("parse_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v109 = R.patternArg(A,K,0,"ps")

do
R.call(v57,v109,"nl")
R.call(v57,v109,"indent")
local v110 = R.list()
while (R.bin("!=",R.call(v51,v109),"dedent") and R.bin("!=",R.call(v51,v109),"eof")) do
if R.bin("==",R.call(v51,v109),"nl") then
R.call(v54,v109)
else
R.call(P["push_back"],v110,R.call(v73,v109))
end
end
R.call(v57,v109,"dedent")
do return v110 end

end
return R.None
end end
error("no matching clause for parse_block") end)
v47["parse_block"] = v61
v62 = R.fn("parse_if",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v111 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v111)
local v112 = R.list()
local v113 = R.call(v74,v111)
R.call(v56,v111,":")
local v114 = R.call(v61,v111)
R.call(P["push_back"],v112,R.list(v113,v114))
while R.bin("==",R.call(v50,v111),"elif") do
R.call(v54,v111)
local v115 = R.call(v74,v111)
R.call(v56,v111,":")
local v116 = R.call(v61,v111)
R.call(P["push_back"],v112,R.list(v115,v116))
end
local v117 = R.list()
if R.bin("==",R.call(v50,v111),"else") then
R.call(v54,v111)
R.call(v56,v111,":")
v117 = R.assign(v117,R.call(v61,v111))
end
do return R.list("if",v112,v117) end

end
return R.None
end end
error("no matching clause for parse_if") end)
v47["parse_if"] = v62
v63 = R.fn("parse_while",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v118 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v118)
local v119 = R.call(v74,v118)
R.call(v56,v118,":")
local v120 = R.call(v61,v118)
do return R.list("while",v119,v120) end

end
return R.None
end end
error("no matching clause for parse_while") end)
v47["parse_while"] = v63
v64 = R.fn("parse_pattern_multi",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v121 = R.patternArg(A,K,0,"ps")

do
local v122 = R.call(v67,v121)
if (not R.call(v55,v121,",")) then
do return v122 end
end
local v123 = R.list(v122)
while true do
R.call(P["push_back"],v123,R.call(v67,v121))
if (not R.call(v55,v121,",")) then
break
end
end
do return R.list("ptuple",v123) end

end
return R.None
end end
error("no matching clause for parse_pattern_multi") end)
v47["parse_pattern_multi"] = v64
v65 = R.fn("parse_for",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v124 = R.patternArg(A,K,0,"ps")
local v125 = R.patternArg(A,K,1,"kind")

do
R.call(v54,v124)
local v126 = R.call(v64,v124)
R.call(v56,v124,"in")
local v127 = R.call(v74,v124)
R.call(v56,v124,":")
local v128 = R.call(v61,v124)
if R.bin("==",v125,"efor") then
do return R.list("for",v126,v127,v128,true) end
end
do return R.list("for",v126,v127,v128,false) end

end
return R.None
end end
error("no matching clause for parse_for") end)
v47["parse_for"] = v65
v66 = R.fn("parse_map_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","typ"},false,false) then
local v129 = R.patternArg(A,K,0,"ps")
local v130 = R.patternArg(A,K,1,"typ")

do
local v131 = R.list()
local v132 = R.list()
if (not R.call(v55,v129,"}")) then
while true do
local v133 = R.call(v49,v129)
local v134 = R.get(v133,R.num("0"))
local v135 = R.get(v133,R.num("1"))
if R.bin("==",v134,"atom") then
R.call(v54,v129)
local v136 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v135,R.num("2"),R.call(P["len"],v135))
R.call(P["push_back"],v131,R.list("atom",v136))
if R.call(v55,v129,":") then
R.call(P["push_back"],v132,R.call(v67,v129))
else
R.call(P["push_back"],v132,R.list("pvar",v136))
end
elseif R.bin("==",v134,"str") then
R.call(v54,v129)
R.call(P["push_back"],v131,R.list("str",v135))
R.call(v56,v129,":")
R.call(P["push_back"],v132,R.call(v67,v129))
elseif R.bin("==",v135,"[") then
R.call(v54,v129)
local v137 = R.call(v74,v129)
R.call(v56,v129,"]")
R.call(v56,v129,":")
R.call(P["push_back"],v131,v137)
R.call(P["push_back"],v132,R.call(v67,v129))
elseif R.bin("==",v134,"name") then
R.call(v54,v129)
R.call(P["push_back"],v131,R.list("atom",v135))
if R.call(v55,v129,":") then
R.call(P["push_back"],v132,R.call(v67,v129))
else
R.call(P["push_back"],v132,R.list("pvar",v135))
end
else
R.call(v48,R.bin("+","bad map pattern key ",v135))
break
end
if (not R.call(v55,v129,",")) then
R.call(v56,v129,"}")
break
end
end
end
do return R.list("pmap",v130,v131,v132) end

end
return R.None
end end
error("no matching clause for parse_map_pattern") end)
v47["parse_map_pattern"] = v66
v67 = R.fn("parse_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v138 = R.patternArg(A,K,0,"ps")

do
local v139 = R.call(v49,v138)
local v140 = R.get(v139,R.num("0"))
local v141 = R.get(v139,R.num("1"))
if R.bin("==",v141,"{") then
R.call(v54,v138)
do return R.call(v66,v138,"") end
end
if ((R.bin("==",v140,"name") and R.bin("==",R.call(v52,v138),"%")) and R.bin("==",R.get(R.call(v53,v138,R.num("2")),R.num("1")),"{")) then
R.call(v54,v138)
R.call(v54,v138)
R.call(v54,v138)
do return R.call(v66,v138,v141) end
end
if R.bin("==",v141,"_") then
R.call(v54,v138)
do return R.list("pwild") end
end
if R.bin("==",v140,"num") then
R.call(v54,v138)
do return R.list("plit",R.list("num",v141)) end
end
if (R.bin("==",v141,"^") or R.bin("==",v141,"$")) then
R.call(v54,v138)
local v142 = R.call(v50,v138)
R.call(v54,v138)
do return R.list("plit",R.list("var",v142)) end
end
if R.bin("==",v140,"str") then
R.call(v54,v138)
if ((R.bin("==",R.call(v50,v138),"<>") or R.bin("==",R.call(v50,v138),"+")) or R.bin("==",R.call(v50,v138),"..")) then
R.call(v54,v138)
do return R.list("pprefix",R.list("str",v141),R.call(v67,v138)) end
end
do return R.list("plit",R.list("str",v141)) end
end
if R.bin("==",v140,"atom") then
R.call(v54,v138)
local v143 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v141,R.num("2"),R.call(P["len"],v141))
do return R.list("plit",R.list("atom",v143)) end
end
if (R.bin("==",v141,"true") or R.bin("==",v141,"false")) then
R.call(v54,v138)
do return R.list("plit",R.list("bool",v141)) end
end
if R.bin("==",v141,"None") then
R.call(v54,v138)
do return R.list("plit",R.list("none")) end
end
if R.bin("==",v141,"[") then
R.call(v54,v138)
local v144 = R.list()
local v145 = R.list()
if (not R.call(v55,v138,"]")) then
while true do
R.call(P["push_back"],v144,R.call(v67,v138))
if R.call(v55,v138,"|") then
v145 = R.assign(v145,R.list(R.call(v67,v138)))
R.call(v56,v138,"]")
break
end
if (not R.call(v55,v138,",")) then
R.call(v56,v138,"]")
break
end
end
end
do return R.list("plist",v144,v145) end
end
if R.bin("==",v141,"(") then
R.call(v54,v138)
local v146 = R.list()
if (not R.call(v55,v138,")")) then
while true do
R.call(P["push_back"],v146,R.call(v67,v138))
if (not R.call(v55,v138,",")) then
R.call(v56,v138,")")
break
end
end
end
do return R.list("ptuple",v146) end
end
if R.bin("==",v140,"name") then
R.call(v54,v138)
if R.bin("==",R.call(v50,v138),"(") then
R.call(v54,v138)
local v147 = R.list()
if (not R.call(v55,v138,")")) then
while true do
R.call(P["push_back"],v147,R.call(v67,v138))
if (not R.call(v55,v138,",")) then
R.call(v56,v138,")")
break
end
end
end
do return R.list("ptag",v141,v147) end
end
do return R.list("pvar",v141) end
end
R.call(v48,R.bin("+","bad pattern token ",v141))
do return R.list("pwild") end

end
return R.None
end end
error("no matching clause for parse_pattern") end)
v47["parse_pattern"] = v67
v68 = R.fn("parse_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v148 = R.patternArg(A,K,0,"ps")

do
R.call(v56,v148,"(")
local v149 = R.list()
local v150 = R.list()
if (not R.call(v55,v148,")")) then
while true do
R.call(P["push_back"],v149,R.call(v67,v148))
if R.call(v55,v148,":") then
while (((R.bin("!=",R.call(v50,v148),",") and R.bin("!=",R.call(v50,v148),")")) and R.bin("!=",R.call(v50,v148),"")) and R.bin("!=",R.call(v50,v148),"\\\\")) do
R.call(v54,v148)
end
end
if R.call(v55,v148,"\\\\") then
R.call(P["push_back"],v150,R.list(R.call(v74,v148)))
else
R.call(P["push_back"],v150,R.list())
end
if (not R.call(v55,v148,",")) then
R.call(v56,v148,")")
break
end
end
end
do return R.list(v149,v150) end

end
return R.None
end end
error("no matching clause for parse_params") end)
v47["parse_params"] = v68
v69 = R.fn("parse_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v151 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v151)
local v152 = R.call(v50,v151)
R.call(v54,v151)
local v153 = R.list()
while true do
if R.bin("==",R.call(v50,v151),"(") then
local v154 = R.call(v68,v151)
local v155 = R.get(v154,R.num("0"))
local v156 = R.get(v154,R.num("1"))
local v157 = R.list()
if R.call(v55,v151,"when") then
v157 = R.assign(v157,R.list(R.call(v74,v151)))
end
if R.call(v55,v151,":") then
while (R.bin("!=",R.call(v50,v151),"=") and R.bin("!=",R.call(v50,v151),"")) do
R.call(v54,v151)
end
end
R.call(v56,v151,"=")
local v158 = R.call(v61,v151)
R.call(P["push_back"],v153,R.list(v155,v156,v157,v158))
else
R.call(v48,"expected function parameters")
break
end
if (R.bin("==",R.call(v50,v151),"fun") and R.bin("==",R.call(v52,v151),v152)) then
R.call(v54,v151)
R.call(v54,v151)
else
break
end
end
do return R.list("fun",v152,v153) end

end
return R.None
end end
error("no matching clause for parse_function") end)
v47["parse_function"] = v69
v70 = R.fn("parse_use",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v159 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v159)
local v160 = R.call(v50,v159)
R.call(v54,v159)
local v161 = "module"
local v162 = R.list()
if R.bin("==",R.call(v50,v159),"...") then
R.call(v54,v159)
v161 = R.assign(v161,"all")
elseif R.call(v55,v159,".") then
if R.bin("==",R.call(v50,v159),"...") then
R.call(v54,v159)
v161 = R.assign(v161,"all")
elseif R.call(v55,v159,"{") then
v161 = R.assign(v161,"group")
if (not R.call(v55,v159,"}")) then
while true do
R.call(P["push_back"],v162,R.call(v50,v159))
R.call(v54,v159)
if (not R.call(v55,v159,",")) then
R.call(v56,v159,"}")
break
end
end
end
else
v161 = R.assign(v161,"member")
R.call(P["push_back"],v162,R.call(v50,v159))
R.call(v54,v159)
end
end
R.call(v58,v159)
do return R.list("use",v160,v161,v162) end

end
return R.None
end end
error("no matching clause for parse_use") end)
v47["parse_use"] = v70
v71 = R.fn("label_active",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","name"},false,false) then
local v163 = R.patternArg(A,K,0,"ps")
local v164 = R.patternArg(A,K,1,"name")

do
if R.bin("<",R.call(P["len"],v163),R.num("4")) then
do return false end
end
for v165 in R.iter(R.get(v163,R.num("3"))) do
if true then
local v166 = v165

if R.bin("==",v166,v164) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_active") end)
v47["label_active"] = v71
v72 = R.fn("scan_top_assign",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","want"},false,false) then
local v167 = R.patternArg(A,K,0,"ps")
local v168 = R.patternArg(A,K,1,"want")

do
local v169 = R.get(v167,R.num("0"))
local v170 = R.get(v167,R.num("1"))
local v171 = R.num("0")
while R.bin("<",v170,R.call(P["len"],v169)) do
local v172 = R.get(v169,v170)
local v173 = R.get(v172,R.num("0"))
local v174 = R.get(v172,R.num("1"))
if (((R.bin("==",v173,"nl") or R.bin("==",v173,"eof")) or R.bin("==",v173,"indent")) or R.bin("==",v173,"dedent")) then
do return false end
end
if (R.bin("==",v171,R.num("0")) and R.bin("==",v174,v168)) then
do return true end
end
if ((R.bin("==",v174,"(") or R.bin("==",v174,"[")) or R.bin("==",v174,"{")) then
v171 = R.assign(v171,R.bin("+",v171,R.num("1")))
elseif ((R.bin("==",v174,")") or R.bin("==",v174,"]")) or R.bin("==",v174,"}")) then
v171 = R.assign(v171,R.bin("-",v171,R.num("1")))
end
v170 = R.assign(v170,R.bin("+",v170,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_top_assign") end)
v47["scan_top_assign"] = v72
v73 = R.fn("parse_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v175 = R.patternArg(A,K,0,"ps")

do
local v176 = R.call(v49,v175)
local v177 = R.get(v176,R.num("1"))
if R.bin("==",v177,"use") then
do return R.call(v70,v175) end
end
if R.bin("==",v177,"fun") then
do return R.call(v69,v175) end
end
if (((R.bin("==",R.get(v176,R.num("0")),"name") or R.bin("==",v177,"block")) and R.bin("==",R.call(v52,v175),":")) and R.bin("==",R.get(R.call(v53,v175,R.num("2")),R.num("0")),"nl")) then
local v178 = v177
R.call(v54,v175)
R.call(v54,v175)
if R.bin("<",R.call(P["len"],v175),R.num("4")) then
R.call(P["push_back"],v175,R.list())
end
R.call(P["push_back"],R.get(v175,R.num("3")),v178)
local v179 = R.call(v61,v175)
R.call(P["remove"],R.get(v175,R.num("3")),R.bin("-",R.call(P["len"],R.get(v175,R.num("3"))),R.num("1")))
do return R.list("labeled",v178,v179) end
end
if R.bin("==",v177,"if") then
do return R.call(v62,v175) end
end
if R.bin("==",v177,"while") then
do return R.call(v63,v175) end
end
if (R.bin("==",v177,"for") or R.bin("==",v177,"efor")) then
do return R.call(v65,v175,v177) end
end
if R.bin("==",v177,"return") then
R.call(v54,v175)
if R.bin("==",R.call(v51,v175),"nl") then
R.call(v57,v175,"nl")
do return R.list("return",R.list("none")) end
end
local v180 = R.call(v74,v175)
R.call(v58,v175)
do return R.list("return",v180) end
end
if R.bin("==",v177,"break") then
R.call(v54,v175)
if R.bin("==",R.call(v51,v175),"nl") then
R.call(v57,v175,"nl")
do return R.list("break") end
end
local v181 = R.call(v49,v175)
if ((R.bin("==",R.get(v181,R.num("0")),"name") and R.bin("==",R.get(R.call(v53,v175,R.num("1")),R.num("0")),"nl")) and R.call(v71,v175,R.get(v181,R.num("1")))) then
R.call(v54,v175)
R.call(v58,v175)
do return R.list("break_label",R.get(v181,R.num("1"))) end
end
local v182 = R.call(v74,v175)
R.call(v58,v175)
do return R.list("break_value",v182) end
end
if (R.bin("==",R.get(v176,R.num("0")),"name") and R.bin("==",R.call(v52,v175),":=")) then
R.call(v54,v175)
R.call(v54,v175)
local v183 = R.call(v74,v175)
R.call(v58,v175)
do return R.list("decl",v177,v183) end
end
if R.call(v72,v175,":=") then
local v184 = R.call(v64,v175)
R.call(v56,v175,":=")
local v185 = R.call(v74,v175)
R.call(v58,v175)
do return R.list("destructure",v184,v185) end
end
local v186 = R.call(v74,v175)
if R.bin("==",R.call(v50,v175),"=") then
R.call(v54,v175)
local v187 = R.call(v74,v175)
R.call(v58,v175)
do return R.list("assign",v186,v187) end
end
R.call(v58,v175)
do return R.list("expr",v186) end

end
return R.None
end end
error("no matching clause for parse_statement") end)
v47["parse_statement"] = v73
v74 = R.fn("parse_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v188 = R.patternArg(A,K,0,"ps")

do
do return R.call(v75,v188,R.num("1")) end

end
return R.None
end end
error("no matching clause for parse_expr") end)
v47["parse_expr"] = v74
v75 = R.fn("parse_binary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","minp"},false,false) then
local v189 = R.patternArg(A,K,0,"ps")
local v190 = R.patternArg(A,K,1,"minp")

do
local v191 = R.call(v76,v189)
while true do
local v192 = R.call(v50,v189)
local v193 = R.call(v59,v192)
if (R.bin("==",v193,R.num("0")) or R.bin("<",v193,v190)) then
break
end
R.call(v54,v189)
local v194 = R.call(v75,v189,R.bin("+",v193,R.num("1")))
v191 = R.assign(v191,R.list("binary",v192,v191,v194))
end
do return v191 end

end
return R.None
end end
error("no matching clause for parse_binary") end)
v47["parse_binary"] = v75
v76 = R.fn("parse_unary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v195 = R.patternArg(A,K,0,"ps")

do
local v196 = R.call(v50,v195)
if ((R.bin("==",v196,"-") or R.bin("==",v196,"not")) or R.bin("==",v196,"!")) then
R.call(v54,v195)
do return R.list("unary",v196,R.call(v76,v195)) end
end
do return R.call(v77,v195) end

end
return R.None
end end
error("no matching clause for parse_unary") end)
v47["parse_unary"] = v76
v77 = R.fn("parse_postfix",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v197 = R.patternArg(A,K,0,"ps")

do
local v198 = R.call(v84,v197)
while true do
if R.bin("==",R.call(v50,v197),"(") then
R.call(v54,v197)
local v199 = R.list()
if (not R.call(v55,v197,")")) then
while true do
R.call(P["push_back"],v199,R.call(v74,v197))
if (not R.call(v55,v197,",")) then
R.call(v56,v197,")")
break
end
end
end
v198 = R.assign(v198,R.list("call",v198,v199))
elseif R.bin("==",R.call(v50,v197),".") then
R.call(v54,v197)
local v200 = R.call(v50,v197)
R.call(v54,v197)
v198 = R.assign(v198,R.list("field",v198,v200))
elseif R.bin("==",R.call(v50,v197),"[") then
R.call(v54,v197)
local v201 = R.call(v74,v197)
R.call(v56,v197,"]")
v198 = R.assign(v198,R.list("index",v198,v201))
elseif R.bin("==",R.call(v50,v197),"?") then
R.call(v54,v197)
v198 = R.assign(v198,R.list("propagate",v198))
else
break
end
end
do return v198 end

end
return R.None
end end
error("no matching clause for parse_postfix") end)
v47["parse_postfix"] = v77
v78 = R.fn("parse_map_entries",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","map_keys","vals"},false,false) then
local v202 = R.patternArg(A,K,0,"ps")
local v203 = R.patternArg(A,K,1,"map_keys")
local v204 = R.patternArg(A,K,2,"vals")

do
while (not R.call(v55,v202,"}")) do
local v205 = R.call(v49,v202)
local v206 = R.get(v205,R.num("0"))
local v207 = R.get(v205,R.num("1"))
if R.bin("==",v206,"atom") then
R.call(v54,v202)
local v208 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v207,R.num("2"),R.call(P["len"],v207))
R.call(P["push_back"],v203,R.list("atom",v208))
if R.call(v55,v202,":") then
R.call(P["push_back"],v204,R.call(v74,v202))
else
R.call(P["push_back"],v204,R.list("var",v208))
end
elseif R.bin("==",v206,"str") then
R.call(v54,v202)
R.call(P["push_back"],v203,R.list("str",v207))
R.call(v56,v202,":")
R.call(P["push_back"],v204,R.call(v74,v202))
elseif R.bin("==",v207,"[") then
R.call(v54,v202)
local v209 = R.call(v74,v202)
R.call(v56,v202,"]")
R.call(v56,v202,":")
R.call(P["push_back"],v203,v209)
R.call(P["push_back"],v204,R.call(v74,v202))
elseif R.bin("==",v206,"name") then
R.call(v54,v202)
R.call(P["push_back"],v203,R.list("atom",v207))
R.call(v56,v202,":")
R.call(P["push_back"],v204,R.call(v74,v202))
else
R.call(v48,R.bin("+","bad map key ",v207))
break
end
if (not R.call(v55,v202,",")) then
R.call(v56,v202,"}")
break
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_map_entries") end)
v47["parse_map_entries"] = v78
v79 = R.fn("parse_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v210 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v51,v210),"nl") then
do return R.list(R.call(v61,v210),true) end
end
local v211 = R.call(v74,v210)
do return R.list(R.list(R.list("expr",v211)),false) end

end
return R.None
end end
error("no matching clause for parse_branch_body") end)
v47["parse_branch_body"] = v79
v80 = R.fn("parse_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v212 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v212)
local v213 = R.list()
local v214 = R.call(v74,v212)
R.call(v56,v212,":")
local v215 = R.call(v79,v212)
R.call(P["push_back"],v213,R.list(v214,R.get(v215,R.num("0"))))
local v216 = R.get(v215,R.num("1"))
while R.bin("==",R.call(v50,v212),"elif") do
R.call(v54,v212)
local v217 = R.call(v74,v212)
R.call(v56,v212,":")
local v218 = R.call(v79,v212)
R.call(P["push_back"],v213,R.list(v217,R.get(v218,R.num("0"))))
v216 = R.assign(v216,R.get(v218,R.num("1")))
end
local v219 = R.list()
if R.bin("==",R.call(v50,v212),"else") then
R.call(v54,v212)
R.call(v56,v212,":")
local v220 = R.call(v79,v212)
v219 = R.assign(v219,R.get(v220,R.num("0")))
v216 = R.assign(v216,R.get(v220,R.num("1")))
end
if v216 then
R.set(v212,R.num("2"),true)
end
do return R.list("ifexpr",v213,v219) end

end
return R.None
end end
error("no matching clause for parse_if_expr") end)
v47["parse_if_expr"] = v80
v81 = R.fn("parse_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v221 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v221)
local v222 = R.list(R.call(v74,v221))
while R.call(v55,v221,",") do
R.call(P["push_back"],v222,R.call(v74,v221))
end
R.call(v56,v221,":")
R.call(v57,v221,"nl")
R.call(v57,v221,"indent")
local v223 = R.list()
while (R.bin("!=",R.call(v51,v221),"dedent") and R.bin("!=",R.call(v51,v221),"eof")) do
if R.bin("==",R.call(v51,v221),"nl") then
R.call(v54,v221)
else
local v224 = R.call(v64,v221)
local v225 = R.list()
if R.call(v55,v221,"when") then
v225 = R.assign(v225,R.list(R.call(v74,v221)))
end
R.call(v56,v221,"=>")
local v226 = R.list()
if R.bin("==",R.call(v51,v221),"nl") then
v226 = R.assign(v226,R.call(v61,v221))
elseif (R.bin("==",R.call(v50,v221),"_") and R.bin("==",R.call(v52,v221),"")) then
R.call(v54,v221)
R.call(v57,v221,"nl")
else
local v227 = R.call(v74,v221)
v226 = R.assign(v226,R.list(R.list("expr",v227)))
R.call(v58,v221)
end
R.call(P["push_back"],v223,R.list(v224,v225,v226))
end
end
R.call(v57,v221,"dedent")
R.set(v221,R.num("2"),true)
do return R.list("matchexpr",v222,v223) end

end
return R.None
end end
error("no matching clause for parse_match_expr") end)
v47["parse_match_expr"] = v81
v82 = R.fn("parse_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v228 = R.patternArg(A,K,0,"ps")
local v229 = R.patternArg(A,K,1,"kind")

do
R.call(v54,v228)
if R.bin("==",v229,"while") then
local v230 = R.call(v74,v228)
R.call(v56,v228,":")
local v231 = R.call(v61,v228)
R.set(v228,R.num("2"),true)
do return R.list("loopexpr","while",v230,R.list(),R.list(),v231) end
end
if (R.bin("==",v229,"for") or R.bin("==",v229,"efor")) then
local v232 = R.call(v64,v228)
R.call(v56,v228,"in")
local v233 = R.call(v74,v228)
R.call(v56,v228,":")
local v234 = R.call(v61,v228)
R.set(v228,R.num("2"),true)
do return R.list("loopexpr",v229,R.list("none"),v232,v233,v234) end
end
R.call(v56,v228,":")
local v235 = R.call(v61,v228)
R.set(v228,R.num("2"),true)
do return R.list("loopexpr","loop",R.list("none"),R.list(),R.list(),v235) end

end
return R.None
end end
error("no matching clause for parse_loop_expr") end)
v47["parse_loop_expr"] = v82
v83 = R.fn("parse_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v236 = R.patternArg(A,K,0,"ps")

do
local v237 = R.list()
if R.call(v55,v236,"}") then
do return v237 end
end
while true do
local v238 = R.call(v49,v236)
local v239 = R.get(v238,R.num("1"))
if R.bin("==",v239,"return") then
R.call(v54,v236)
if (R.bin("==",R.call(v50,v236),"}") or R.bin("==",R.call(v50,v236),";")) then
R.call(P["push_back"],v237,R.list("return",R.list("none")))
else
R.call(P["push_back"],v237,R.list("return",R.call(v74,v236)))
end
elseif R.bin("==",v239,"break") then
R.call(v54,v236)
if (R.bin("==",R.call(v50,v236),"}") or R.bin("==",R.call(v50,v236),";")) then
R.call(P["push_back"],v237,R.list("break"))
else
R.call(P["push_back"],v237,R.list("break_value",R.call(v74,v236)))
end
elseif (R.bin("==",R.get(v238,R.num("0")),"name") and R.bin("==",R.call(v52,v236),":=")) then
R.call(v54,v236)
R.call(v54,v236)
R.call(P["push_back"],v237,R.list("decl",v239,R.call(v74,v236)))
else
local v240 = R.call(v74,v236)
if R.bin("==",R.call(v50,v236),"=") then
R.call(v54,v236)
R.call(P["push_back"],v237,R.list("assign",v240,R.call(v74,v236)))
else
R.call(P["push_back"],v237,R.list("expr",v240))
end
end
if R.call(v55,v236,"}") then
break
end
R.call(v56,v236,";")
if R.call(v55,v236,"}") then
break
end
end
do return v237 end

end
return R.None
end end
error("no matching clause for parse_closure_body") end)
v47["parse_closure_body"] = v83
v84 = R.fn("parse_primary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v241 = R.patternArg(A,K,0,"ps")

do
local v242 = R.call(v49,v241)
local v243 = R.get(v242,R.num("0"))
local v244 = R.get(v242,R.num("1"))
if R.bin("==",v244,"if") then
do return R.call(v80,v241) end
end
if R.bin("==",v244,"match") then
do return R.call(v81,v241) end
end
if (((R.bin("==",v244,"loop") or R.bin("==",v244,"while")) or R.bin("==",v244,"for")) or R.bin("==",v244,"efor")) then
do return R.call(v82,v241,v244) end
end
if R.bin("==",v244,"{") then
R.call(v54,v241)
local v245 = R.list()
local v246 = R.list()
R.call(v78,v241,v245,v246)
do return R.list("maplit","",v245,v246) end
end
if ((R.bin("==",v243,"name") and R.bin("==",R.call(v52,v241),"%")) and R.bin("==",R.get(R.call(v53,v241,R.num("2")),R.num("1")),"{")) then
R.call(v54,v241)
R.call(v54,v241)
R.call(v54,v241)
local v247 = R.list()
local v248 = R.list()
R.call(v78,v241,v247,v248)
do return R.list("maplit",v244,v247,v248) end
end
if R.bin("==",v244,"(") then
R.call(v54,v241)
if R.call(v55,v241,")") then
do return R.list("tuple",R.list()) end
end
local v249 = R.call(v74,v241)
if R.call(v55,v241,")") then
do return v249 end
end
R.call(v56,v241,",")
local v250 = R.list(v249)
if (not R.call(v55,v241,")")) then
while true do
R.call(P["push_back"],v250,R.call(v74,v241))
if (not R.call(v55,v241,",")) then
R.call(v56,v241,")")
break
end
end
end
do return R.list("tuple",v250) end
end
if R.bin("==",v244,"[") then
R.call(v54,v241)
local v251 = R.list()
if (not R.call(v55,v241,"]")) then
while true do
R.call(P["push_back"],v251,R.call(v74,v241))
if (not R.call(v55,v241,",")) then
R.call(v56,v241,"]")
break
end
end
end
do return R.list("list",v251) end
end
if (R.bin("==",v244,"|") or R.bin("==",v244,"||")) then
R.call(v54,v241)
local v252 = R.list()
if (R.bin("==",v244,"|") and (not R.call(v55,v241,"|"))) then
while true do
R.call(P["push_back"],v252,R.call(v67,v241))
if R.call(v55,v241,":") then
while ((R.bin("!=",R.call(v50,v241),",") and R.bin("!=",R.call(v50,v241),"|")) and R.bin("!=",R.call(v50,v241),"")) do
R.call(v54,v241)
end
end
if (not R.call(v55,v241,",")) then
R.call(v56,v241,"|")
break
end
end
end
R.call(v56,v241,"{")
local v253 = R.call(v83,v241)
do return R.list("closure",v252,v253) end
end
R.call(v54,v241)
if R.bin("==",v243,"num") then
do return R.list("num",v244) end
end
if R.bin("==",v243,"str") then
do return R.list("str",v244) end
end
if (R.bin("==",v244,"true") or R.bin("==",v244,"false")) then
do return R.list("bool",v244) end
end
if R.bin("==",v244,"None") then
do return R.list("none") end
end
if R.bin("==",v243,"atom") then
local v254 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v244,R.num("2"),R.call(P["len"],v244))
do return R.list("atom",v254) end
end
if R.bin("==",v243,"name") then
do return R.list("var",v244) end
end
R.call(v48,R.bin("+","unexpected token ",v244))
do return R.list("none") end

end
return R.None
end end
error("no matching clause for parse_primary") end)
v47["parse_primary"] = v84
local v255 = {__module=true}
local v256
local v257
local v258
local v259
local v260
local v261
local v262
local v263
local v264
local v265
local v266
local v267
local v268
local v269
local v270
local v271
local v272
local v273
local v274
local v275
local v276
local v277
local v278
local v279
local v280
local v281
local v282
local v283
local v284
local v285
local v286
local v287
local v288
local v289
local v290
local v291
local v292
v256 = R.fn("builtin_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list("Lua","print","str","Some","Ok","Err","filter","map","transform","size","len","empty","all","any","for_each","sum","reduce","fold","collect","enumerate","range","zip","keys","values","at","front","back","capacity","reserve","shrink_to_fit","insert","push_back","push_front","push","append","emplace_back","remove","pop_back","pop_front","pop","erase","clear","resize","extend","assign","slice","swap","reverse","sort","sorted","find_if","find","contains","count","split","join","lower","upper","trim","trim_start","trim_end","starts_with","ends_with","replace","utf8_len","utf8_chars","utf8_slice","is_some","is_none","is_ok","is_err","ok","err","unwrap","unwrap_err","expect","expect_err","unwrap_or","unwrap_or_else","map_err","and_then","or_else","or","ok_or","ok_or_else","is_some_and","is_ok_and","inspect","map_or","map_or_else","flatten","flat_map","filter_map","partition","group_by","unique","take","skip","take_while","skip_while","min_by","max_by","sort_by","index_of","sum_by","entries","has_key","get_or","merge","map_values","put","update","abs","min","max","clamp","floor","ceil","round","gcd","divmod","parse_int","parse_decimal","sqrt","pow","random","random_int","random_seed","cli_args","env","read_file","write_file","read_stdin","exit","path_join","path_dirname","path_basename","path_ext") end

end
return R.None
end end
error("no matching clause for builtin_list") end)
v255["builtin_list"] = v256
v257 = R.fn("in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v293 = R.patternArg(A,K,0,"items")
local v294 = R.patternArg(A,K,1,"want")

do
for v295 in R.iter(v293) do
if true then
local v296 = v295

if R.bin("==",v296,v294) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_list") end)
v255["in_list"] = v257
v258 = R.fn("is_builtin",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v297 = R.patternArg(A,K,0,"name")

do
do return R.call(v257,R.call(v256),v297) end

end
return R.None
end end
error("no matching clause for is_builtin") end)
v255["is_builtin"] = v258
v259 = R.fn("builtin_ref",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v298 = R.patternArg(A,K,0,"name")

do
if (((((R.bin("==",v298,"Lua") or R.bin("==",v298,"print")) or R.bin("==",v298,"str")) or R.bin("==",v298,"Some")) or R.bin("==",v298,"Ok")) or R.bin("==",v298,"Err")) then
do return R.bin("+",R.bin("+","R[",R.call(v270,v298)),"]") end
end
do return R.bin("+",R.bin("+","P[",R.call(v270,v298)),"]") end

end
return R.None
end end
error("no matching clause for builtin_ref") end)
v255["builtin_ref"] = v259
v260 = R.fn("is_user_fn",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v299 = R.patternArg(A,K,0,"name")
local v300 = R.patternArg(A,K,1,"ctx")

do
do return R.call(v257,R.get(v300,R.num("0")),v299) end

end
return R.None
end end
error("no matching clause for is_user_fn") end)
v255["is_user_fn"] = v260
v261 = R.fn("add_local_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"out","name"},false,false) then
local v301 = R.patternArg(A,K,0,"out")
local v302 = R.patternArg(A,K,1,"name")

do
if (not R.call(v257,v301,v302)) then
R.call(P["push_back"],v301,v302)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_local_name") end)
v255["add_local_name"] = v261
v262 = R.fn("collect_pat_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","out"},false,false) then
local v303 = R.patternArg(A,K,0,"pat")
local v304 = R.patternArg(A,K,1,"out")

do
local v305 = R.get(v303,R.num("0"))
if R.bin("==",v305,"pvar") then
R.call(v261,v304,R.get(v303,R.num("1")))
elseif R.bin("==",v305,"plist") then
for v306 in R.iter(R.get(v303,R.num("1"))) do
if true then
local v307 = v306

R.call(v262,v307,v304)
end end
for v308 in R.iter(R.get(v303,R.num("2"))) do
if true then
local v309 = v308

R.call(v262,v309,v304)
end end
elseif R.bin("==",v305,"ptag") then
for v310 in R.iter(R.get(v303,R.num("2"))) do
if true then
local v311 = v310

R.call(v262,v311,v304)
end end
elseif R.bin("==",v305,"ptuple") then
for v312 in R.iter(R.get(v303,R.num("1"))) do
if true then
local v313 = v312

R.call(v262,v313,v304)
end end
elseif R.bin("==",v305,"pmap") then
for v314 in R.iter(R.get(v303,R.num("2"))) do
if true then
local v315 = v314

R.call(v263,v315,v304)
end end
for v316 in R.iter(R.get(v303,R.num("3"))) do
if true then
local v317 = v316

R.call(v262,v317,v304)
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_pat_locals") end)
v255["collect_pat_locals"] = v262
v263 = R.fn("collect_expr_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","out"},false,false) then
local v318 = R.patternArg(A,K,0,"node")
local v319 = R.patternArg(A,K,1,"out")

do
local v320 = R.get(v318,R.num("0"))
if R.bin("==",v320,"closure") then
for v321 in R.iter(R.get(v318,R.num("1"))) do
if true then
local v322 = v321

R.call(v262,v322,v319)
end end
R.call(v264,R.get(v318,R.num("2")),v319)
elseif R.bin("==",v320,"ifexpr") then
for v323 in R.iter(R.get(v318,R.num("1"))) do
if true then
local v324 = v323

R.call(v263,R.get(v324,R.num("0")),v319)
R.call(v264,R.get(v324,R.num("1")),v319)
end end
R.call(v264,R.get(v318,R.num("2")),v319)
elseif R.bin("==",v320,"matchexpr") then
for v325 in R.iter(R.get(v318,R.num("1"))) do
if true then
local v326 = v325

R.call(v263,v326,v319)
end end
for v327 in R.iter(R.get(v318,R.num("2"))) do
if true then
local v328 = v327

R.call(v262,R.get(v328,R.num("0")),v319)
for v329 in R.iter(R.get(v328,R.num("1"))) do
if true then
local v330 = v329

R.call(v263,v330,v319)
end end
R.call(v264,R.get(v328,R.num("2")),v319)
end end
elseif R.bin("==",v320,"loopexpr") then
R.call(v263,R.get(v318,R.num("2")),v319)
if R.bin(">",R.call(P["len"],R.get(v318,R.num("3"))),R.num("0")) then
R.call(v262,R.get(v318,R.num("3")),v319)
end
if R.bin(">",R.call(P["len"],R.get(v318,R.num("4"))),R.num("0")) then
R.call(v263,R.get(v318,R.num("4")),v319)
end
R.call(v264,R.get(v318,R.num("5")),v319)
elseif R.bin("==",v320,"call") then
R.call(v263,R.get(v318,R.num("1")),v319)
for v331 in R.iter(R.get(v318,R.num("2"))) do
if true then
local v332 = v331

R.call(v263,v332,v319)
end end
elseif R.bin("==",v320,"field") then
R.call(v263,R.get(v318,R.num("1")),v319)
elseif R.bin("==",v320,"index") then
R.call(v263,R.get(v318,R.num("1")),v319)
R.call(v263,R.get(v318,R.num("2")),v319)
elseif (R.bin("==",v320,"list") or R.bin("==",v320,"tuple")) then
for v333 in R.iter(R.get(v318,R.num("1"))) do
if true then
local v334 = v333

R.call(v263,v334,v319)
end end
elseif R.bin("==",v320,"maplit") then
for v335 in R.iter(R.get(v318,R.num("2"))) do
if true then
local v336 = v335

R.call(v263,v336,v319)
end end
for v337 in R.iter(R.get(v318,R.num("3"))) do
if true then
local v338 = v337

R.call(v263,v338,v319)
end end
elseif R.bin("==",v320,"unary") then
R.call(v263,R.get(v318,R.num("2")),v319)
elseif R.bin("==",v320,"binary") then
R.call(v263,R.get(v318,R.num("2")),v319)
R.call(v263,R.get(v318,R.num("3")),v319)
elseif R.bin("==",v320,"propagate") then
R.call(v263,R.get(v318,R.num("1")),v319)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_expr_locals") end)
v255["collect_expr_locals"] = v263
v264 = R.fn("collect_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v339 = R.patternArg(A,K,0,"stmts")
local v340 = R.patternArg(A,K,1,"out")

do
for v341 in R.iter(v339) do
if true then
local v342 = v341

local v343 = R.get(v342,R.num("0"))
if R.bin("==",v343,"decl") then
R.call(v261,v340,R.get(v342,R.num("1")))
R.call(v263,R.get(v342,R.num("2")),v340)
elseif R.bin("==",v343,"destructure") then
R.call(v262,R.get(v342,R.num("1")),v340)
R.call(v263,R.get(v342,R.num("2")),v340)
elseif R.bin("==",v343,"labeled") then
R.call(v264,R.get(v342,R.num("2")),v340)
elseif R.bin("==",v343,"assign") then
if R.bin("==",R.get(R.get(v342,R.num("1")),R.num("0")),"var") then
R.call(v261,v340,R.get(R.get(v342,R.num("1")),R.num("1")))
end
R.call(v263,R.get(v342,R.num("2")),v340)
elseif R.bin("==",v343,"expr") then
R.call(v263,R.get(v342,R.num("1")),v340)
elseif R.bin("==",v343,"return") then
R.call(v263,R.get(v342,R.num("1")),v340)
elseif R.bin("==",v343,"break_value") then
R.call(v263,R.get(v342,R.num("1")),v340)
elseif R.bin("==",v343,"if") then
for v344 in R.iter(R.get(v342,R.num("1"))) do
if true then
local v345 = v344

R.call(v263,R.get(v345,R.num("0")),v340)
R.call(v264,R.get(v345,R.num("1")),v340)
end end
R.call(v264,R.get(v342,R.num("2")),v340)
elseif R.bin("==",v343,"while") then
R.call(v263,R.get(v342,R.num("1")),v340)
R.call(v264,R.get(v342,R.num("2")),v340)
elseif R.bin("==",v343,"for") then
R.call(v262,R.get(v342,R.num("1")),v340)
R.call(v263,R.get(v342,R.num("2")),v340)
R.call(v264,R.get(v342,R.num("3")),v340)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_stmt_locals") end)
v255["collect_stmt_locals"] = v264
v265 = R.fn("child_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","extra"},false,false) then
local v346 = R.patternArg(A,K,0,"ctx")
local v347 = R.patternArg(A,K,1,"extra")

do
local v348 = R.list()
if R.bin(">",R.call(P["len"],v346),R.num("5")) then
for v349 in R.iter(R.get(v346,R.num("5"))) do
if true then
local v350 = v349

R.call(P["push_back"],v348,v350)
end end
end
for v351 in R.iter(v347) do
if true then
local v352 = v351

R.call(v261,v348,v352)
end end
local v353 = R.list()
if R.bin(">",R.call(P["len"],v346),R.num("6")) then
for v354 in R.iter(R.get(v346,R.num("6"))) do
if true then
local v355 = v354

R.call(P["push_back"],v353,v355)
end end
end
do return R.list(R.get(v346,R.num("0")),R.get(v346,R.num("1")),R.get(v346,R.num("2")),R.get(v346,R.num("3")),R.get(v346,R.num("4")),v348,v353) end

end
return R.None
end end
error("no matching clause for child_ctx") end)
v255["child_ctx"] = v265
v266 = R.fn("child_label_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v356 = R.patternArg(A,K,0,"ctx")
local v357 = R.patternArg(A,K,1,"label")

do
local v358 = R.list()
if R.bin(">",R.call(P["len"],v356),R.num("6")) then
for v359 in R.iter(R.get(v356,R.num("6"))) do
if true then
local v360 = v359

R.call(P["push_back"],v358,v360)
end end
end
R.call(P["push_back"],v358,v357)
local v361 = R.list()
if R.bin(">",R.call(P["len"],v356),R.num("5")) then
for v362 in R.iter(R.get(v356,R.num("5"))) do
if true then
local v363 = v362

R.call(P["push_back"],v361,v363)
end end
end
do return R.list(R.get(v356,R.num("0")),R.get(v356,R.num("1")),R.get(v356,R.num("2")),R.get(v356,R.num("3")),R.get(v356,R.num("4")),v361,v358) end

end
return R.None
end end
error("no matching clause for child_label_ctx") end)
v255["child_label_ctx"] = v266
v267 = R.fn("label_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v364 = R.patternArg(A,K,0,"ctx")
local v365 = R.patternArg(A,K,1,"label")

do
if R.bin("<=",R.call(P["len"],v364),R.num("6")) then
do return false end
end
for v366 in R.iter(R.get(v364,R.num("6"))) do
if true then
local v367 = v366

if R.bin("==",v367,v365) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_present") end)
v255["label_present"] = v267
v268 = R.fn("alias_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v368 = R.patternArg(A,K,0,"name")
local v369 = R.patternArg(A,K,1,"ctx")

do
for v370 in R.iter(R.get(v369,R.num("4"))) do
if true then
local v371 = v370

if R.bin("==",R.get(v371,R.num("0")),v368) then
do return R.get(v371,R.num("1")) end
end
end end
for v372 in R.iter(R.get(v369,R.num("1"))) do
if true then
local v373 = v372

if R.bin("==",R.get(v373,R.num("0")),v368) then
do return R.get(v373,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for alias_target") end)
v255["alias_target"] = v268
v269 = R.fn("module_field_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","field","ctx"},false,false) then
local v374 = R.patternArg(A,K,0,"root")
local v375 = R.patternArg(A,K,1,"field")
local v376 = R.patternArg(A,K,2,"ctx")

do
for v377 in R.iter(R.get(v376,R.num("2"))) do
if true then
local v378 = v377

if R.bin("==",R.get(v378,R.num("0")),v374) then
if R.call(v257,R.get(v378,R.num("1")),v375) then
do return R.bin("+",R.bin("+",R.bin("+","simp_",v374),"__"),v375) end
end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for module_field_target") end)
v255["module_field_target"] = v269
v270 = R.fn("lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v379 = R.patternArg(A,K,0,"s")

do
local v380 = R.list()
R.call(P["push_back"],v380,"\"")
local v381 = R.num("1")
local v382 = R.call(P["len"],v379)
while R.bin("<=",v381,v382) do
local v383 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v379,v381)
if R.bin("==",v383,R.num("34")) then
R.call(P["push_back"],v380,"\\\"")
elseif R.bin("==",v383,R.num("92")) then
R.call(P["push_back"],v380,"\\\\")
elseif R.bin("==",v383,R.num("10")) then
R.call(P["push_back"],v380,"\\n")
elseif R.bin("==",v383,R.num("13")) then
R.call(P["push_back"],v380,"\\r")
elseif R.bin("==",v383,R.num("9")) then
R.call(P["push_back"],v380,"\\t")
else
R.call(P["push_back"],v380,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v379,v381,v381))
end
v381 = R.assign(v381,R.bin("+",v381,R.num("1")))
end
R.call(P["push_back"],v380,"\"")
do return R.call(P["join"],v380,"") end

end
return R.None
end end
error("no matching clause for lua_quote") end)
v255["lua_quote"] = v270
v271 = R.fn("trim_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v384 = R.patternArg(A,K,0,"s")

do
local v385 = R.num("1")
local v386 = R.call(P["len"],v384)
while (R.bin("<=",v385,v386) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v384,v385),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v384,v385),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v384,v385),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v384,v385),R.num("13")))) do
v385 = R.assign(v385,R.bin("+",v385,R.num("1")))
end
while (R.bin(">=",v386,v385) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v384,v386),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v384,v386),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v384,v386),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v384,v386),R.num("13")))) do
v386 = R.assign(v386,R.bin("-",v386,R.num("1")))
end
if R.bin("<",v386,v385) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v384,v385,v386) end

end
return R.None
end end
error("no matching clause for trim_text") end)
v255["trim_text"] = v271
v272 = R.fn("interpolation_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","open_at","last"},false,false) then
local v387 = R.patternArg(A,K,0,"raw")
local v388 = R.patternArg(A,K,1,"open_at")
local v389 = R.patternArg(A,K,2,"last")

do
local v390 = R.num("1")
local v391 = R.bin("+",v388,R.num("1"))
local v392 = R.num("0")
while R.bin("<=",v391,v389) do
local v393 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v387,v391)
if R.bin("!=",v392,R.num("0")) then
if R.bin("==",v393,R.num("92")) then
v391 = R.assign(v391,R.bin("+",v391,R.num("2")))
elseif R.bin("==",v393,v392) then
v392 = R.assign(v392,R.num("0"))
v391 = R.assign(v391,R.bin("+",v391,R.num("1")))
else
v391 = R.assign(v391,R.bin("+",v391,R.num("1")))
end
elseif (R.bin("==",v393,R.num("34")) or R.bin("==",v393,R.num("96"))) then
v392 = R.assign(v392,v393)
v391 = R.assign(v391,R.bin("+",v391,R.num("1")))
elseif R.bin("==",v393,R.num("123")) then
v390 = R.assign(v390,R.bin("+",v390,R.num("1")))
v391 = R.assign(v391,R.bin("+",v391,R.num("1")))
elseif R.bin("==",v393,R.num("125")) then
v390 = R.assign(v390,R.bin("-",v390,R.num("1")))
if R.bin("==",v390,R.num("0")) then
do return v391 end
end
v391 = R.assign(v391,R.bin("+",v391,R.num("1")))
else
v391 = R.assign(v391,R.bin("+",v391,R.num("1")))
end
end
R.call(v47["fail"],"unterminated string interpolation")
do return v389 end

end
return R.None
end end
error("no matching clause for interpolation_end") end)
v255["interpolation_end"] = v272
v273 = R.fn("cg_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","ctx"},false,false) then
local v394 = R.patternArg(A,K,0,"raw")
local v395 = R.patternArg(A,K,1,"ctx")

do
local v396 = R.bin("-",R.call(P["len"],v394),R.num("1"))
local v397 = R.list()
local v398 = R.list()
local v399 = R.num("2")
while R.bin("<=",v399,v396) do
local v400 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v394,v399)
if R.bin("==",v400,R.num("92")) then
if R.bin(">",R.bin("+",v399,R.num("1")),v396) then
R.call(v47["fail"],"unterminated string escape")
end
local v401 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v394,R.bin("+",v399,R.num("1")))
if R.bin("==",v401,R.num("110")) then
R.call(P["push_back"],v398,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("10")))
elseif R.bin("==",v401,R.num("116")) then
R.call(P["push_back"],v398,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("9")))
elseif R.bin("==",v401,R.num("114")) then
R.call(P["push_back"],v398,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("13")))
elseif ((((((R.bin("==",v401,R.num("92")) or R.bin("==",v401,R.num("34"))) or R.bin("==",v401,R.num("39"))) or R.bin("==",v401,R.num("123"))) or R.bin("==",v401,R.num("125"))) or R.bin("==",v401,R.num("36"))) or R.bin("==",v401,R.num("35"))) then
R.call(P["push_back"],v398,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v401))
else
R.call(v47["fail"],R.bin("+","invalid string escape near ",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v394,v399,R.bin("+",v399,R.num("1")))))
end
v399 = R.assign(v399,R.bin("+",v399,R.num("2")))
elseif (R.bin("==",v400,R.num("123")) or (((R.bin("==",v400,R.num("36")) or R.bin("==",v400,R.num("35"))) and R.bin("<=",R.bin("+",v399,R.num("1")),v396)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v394,R.bin("+",v399,R.num("1"))),R.num("123")))) then
local v402 = v399
if (R.bin("==",v400,R.num("36")) or R.bin("==",v400,R.num("35"))) then
v402 = R.assign(v402,R.bin("+",v399,R.num("1")))
end
if R.bin(">",R.call(P["len"],v398),R.num("0")) then
R.call(P["push_back"],v397,R.call(v270,R.call(P["join"],v398,"")))
v398 = R.assign(v398,R.list())
end
local v403 = R.call(v272,v394,v402,v396)
local v404 = R.call(v271,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v394,R.bin("+",v402,R.num("1")),R.bin("-",v403,R.num("1"))))
if R.bin("==",v404,"") then
R.call(v47["fail"],"empty string interpolation")
end
local v405 = R.call(v1["lex"],v404)
local v406 = R.list(v405,R.num("0"),false,R.list())
local v407 = R.call(v47["parse_expr"],v406)
R.call(P["push_back"],v397,R.bin("+",R.bin("+","R.str(",R.call(v278,v407,v395)),")"))
v399 = R.assign(v399,R.bin("+",v403,R.num("1")))
else
R.call(P["push_back"],v398,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v394,v399,v399))
v399 = R.assign(v399,R.bin("+",v399,R.num("1")))
end
end
if R.bin(">",R.call(P["len"],v398),R.num("0")) then
R.call(P["push_back"],v397,R.call(v270,R.call(P["join"],v398,"")))
end
if R.bin("==",R.call(P["len"],v397),R.num("0")) then
do return "\"\"" end
end
if R.bin("==",R.call(P["len"],v397),R.num("1")) then
do return R.get(v397,R.num("0")) end
end
do return R.bin("+",R.bin("+","(",R.call(P["join"],v397," .. ")),")") end

end
return R.None
end end
error("no matching clause for cg_string") end)
v255["cg_string"] = v273
v274 = R.fn("spaces",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"level"},false,false) then
local v408 = R.patternArg(A,K,0,"level")

do
local v409 = R.list()
local v410 = R.num("0")
while R.bin("<",v410,v408) do
R.call(P["push_back"],v409,"    ")
v410 = R.assign(v410,R.bin("+",v410,R.num("1")))
end
do return R.call(P["join"],v409,"") end

end
return R.None
end end
error("no matching clause for spaces") end)
v255["spaces"] = v274
v275 = R.fn("cg_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","body","level","ctx"},false,false) then
local v411 = R.patternArg(A,K,0,"lines")
local v412 = R.patternArg(A,K,1,"body")
local v413 = R.patternArg(A,K,2,"level")
local v414 = R.patternArg(A,K,3,"ctx")

do
local v415 = R.num("0")
while R.bin("<",v415,R.call(P["len"],v412)) do
local v416 = R.get(v412,v415)
if (R.bin("==",v415,R.bin("-",R.call(P["len"],v412),R.num("1"))) and R.bin("==",R.get(v416,R.num("0")),"expr")) then
R.call(P["push_back"],v411,R.bin("+",R.bin("+",R.bin("+",R.call(v274,v413),"do return "),R.call(v278,R.get(v416,R.num("1")),v414))," end"))
else
R.call(v280,v411,v416,v413,v414)
end
v415 = R.assign(v415,R.bin("+",v415,R.num("1")))
end
R.call(P["push_back"],v411,R.bin("+",R.call(v274,v413),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_closure_body") end)
v255["cg_closure_body"] = v275
v276 = R.fn("cg_closure",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v417 = R.patternArg(A,K,0,"node")
local v418 = R.patternArg(A,K,1,"ctx")

do
local v419 = R.get(v417,R.num("1"))
local v420 = R.get(v417,R.num("2"))
local v421 = R.list()
for v422 in R.iter(v419) do
if true then
local v423 = v422

R.call(v262,v423,v421)
end end
R.call(v264,v420,v421)
local v424 = R.call(v265,v418,v421)
local v425 = R.list()
for v426 in R.iter(v419) do
if true then
local v427 = v426

R.call(P["push_back"],v425,R.call(v286,v427))
end end
local v428 = R.bin("+",R.bin("+","{",R.call(P["join"],v425,", ")),"}")
local v429 = R.list()
local v430 = R.list()
local v431 = R.list()
local v432 = R.num("0")
while R.bin("<",v432,R.call(P["len"],v419)) do
local v433 = R.call(v286,R.get(v419,v432))
local v434 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v432)),", "),v433),")")
local v435 = R.call(v287,R.get(v419,v432),v434,v431,v424)
if R.bin("!=",R.get(v435,R.num("0")),"true") then
R.call(P["push_back"],v429,R.get(v435,R.num("0")))
end
for v436 in R.iter(R.get(v435,R.num("1"))) do
if true then
local v437 = v436

R.call(P["push_back"],v430,v437)
end end
v432 = R.assign(v432,R.bin("+",v432,R.num("1")))
end
local v438 = R.bin("+",R.bin("+","R.patternArgs(A,K,",v428),",false,false)")
if R.bin(">",R.call(P["len"],v429),R.num("0")) then
v438 = R.assign(v438,R.bin("+",R.bin("+",v438," and "),R.call(P["join"],v429," and ")))
end
local v439 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v270,"<closure>")),",function(...) local A,K=R.args(...)"))
R.call(P["push_back"],v439,"    local G={}")
R.call(P["push_back"],v439,R.bin("+",R.bin("+","    if ",v438)," then"))
for v440 in R.iter(v430) do
if true then
local v441 = v440

R.call(P["push_back"],v439,R.bin("+","        ",v441))
end end
R.call(v275,v439,v420,R.num("3"),v424)
R.call(P["push_back"],v439,"    end")
R.call(P["push_back"],v439,R.bin("+",R.bin("+","    error(",R.call(v270,"no matching clause for <closure>")),")"))
R.call(P["push_back"],v439,"end)")
do return R.call(P["join"],v439,"\n") end

end
return R.None
end end
error("no matching clause for cg_closure") end)
v255["cg_closure"] = v276
v277 = R.fn("cg_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args","ctx"},false,false) then
local v442 = R.patternArg(A,K,0,"args")
local v443 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v442),R.num("0")) then
do return "" end
end
local v444 = R.list()
for v445 in R.iter(v442) do
if true then
local v446 = v445

R.call(P["push_back"],v444,R.call(v278,v446,v443))
end end
do return R.bin("+",", ",R.call(P["join"],v444,", ")) end

end
return R.None
end end
error("no matching clause for cg_args") end)
v255["cg_args"] = v277
v278 = R.fn("cg_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v447 = R.patternArg(A,K,0,"node")
local v448 = R.patternArg(A,K,1,"ctx")

do
local v449 = R.get(v447,R.num("0"))
if R.bin("==",v449,"num") then
do return R.bin("+",R.bin("+","R.num(",R.call(v270,R.get(v447,R.num("1")))),")") end
end
if R.bin("==",v449,"str") then
local v450 = R.get(v447,R.num("1"))
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v450,R.num("1"),R.num("1")),"`") then
local v451 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v450,R.num("2"),R.bin("-",R.call(P["len"],v450),R.num("1")))
do return R.call(v270,v451) end
end
do return R.call(v273,v450,v448) end
end
if R.bin("==",v449,"bool") then
do return R.get(v447,R.num("1")) end
end
if R.bin("==",v449,"none") then
do return "R.None" end
end
if R.bin("==",v449,"atom") then
do return R.bin("+",R.bin("+","R.atom(",R.call(v270,R.get(v447,R.num("1")))),")") end
end
if R.bin("==",v449,"var") then
local v452 = R.get(v447,R.num("1"))
if (R.bin(">",R.call(P["len"],v448),R.num("5")) and R.call(v257,R.get(v448,R.num("5")),v452)) then
do return R.bin("+","v_",v452) end
end
local v453 = R.call(v268,v452,v448)
if R.bin("!=",v453,"") then
do return v453 end
end
if R.call(v260,v452,v448) then
do return R.bin("+","simp_",v452) end
end
if R.call(v258,v452) then
do return R.call(v259,v452) end
end
do return R.bin("+","v_",v452) end
end
if R.bin("==",v449,"list") then
local v454 = R.get(v447,R.num("1"))
local v455 = R.list()
for v456 in R.iter(v454) do
if true then
local v457 = v456

R.call(P["push_back"],v455,R.call(v278,v457,v448))
end end
do return R.bin("+",R.bin("+","R.list(",R.call(P["join"],v455,", ")),")") end
end
if R.bin("==",v449,"tuple") then
local v458 = R.get(v447,R.num("1"))
local v459 = R.list()
for v460 in R.iter(v458) do
if true then
local v461 = v460

R.call(P["push_back"],v459,R.call(v278,v461,v448))
end end
do return R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v459,", ")),")") end
end
if R.bin("==",v449,"propagate") then
do return R.bin("+",R.bin("+","R.propagate(",R.call(v278,R.get(v447,R.num("1")),v448)),")") end
end
if R.bin("==",v449,"field") then
local v462 = R.get(v447,R.num("1"))
if (R.bin("==",R.get(v462,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v448),R.num("5")) and R.call(v257,R.get(v448,R.num("5")),R.get(v462,R.num("1")))))) then
local v463 = R.call(v269,R.get(v462,R.num("1")),R.get(v447,R.num("2")),v448)
if R.bin("!=",v463,"") then
do return v463 end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",R.call(v278,R.get(v447,R.num("1")),v448)),", "),R.call(v270,R.get(v447,R.num("2")))),")") end
end
if R.bin("==",v449,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v278,R.get(v447,R.num("1")),v448)),", "),R.call(v278,R.get(v447,R.num("2")),v448)),")") end
end
if R.bin("==",v449,"call") then
local v464 = R.get(v447,R.num("1"))
if R.bin("==",R.get(v464,R.num("0")),"field") then
local v465 = R.get(v464,R.num("1"))
local v466 = R.get(v464,R.num("2"))
if (R.bin("==",R.get(v465,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v448),R.num("5")) and R.call(v257,R.get(v448,R.num("5")),R.get(v465,R.num("1")))))) then
local v467 = R.call(v269,R.get(v465,R.num("1")),v466,v448)
if R.bin("!=",v467,"") then
do return R.bin("+",R.bin("+",R.bin("+","R.call(",v467),R.call(v277,R.get(v447,R.num("2")),v448)),")") end
end
end
local v468 = R.bin("+","v_",v466)
if (R.bin(">",R.call(P["len"],v448),R.num("5")) and R.call(v257,R.get(v448,R.num("5")),v466)) then
v468 = R.assign(v468,R.bin("+","v_",v466))
else
local v469 = R.call(v268,v466,v448)
if R.bin("!=",v469,"") then
v468 = R.assign(v468,v469)
elseif R.call(v260,v466,v448) then
v468 = R.assign(v468,R.bin("+","simp_",v466))
elseif R.call(v258,v466) then
v468 = R.assign(v468,R.call(v259,v466))
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.dot(",R.call(v278,v465,v448)),", "),R.call(v270,v466)),", "),v468),R.call(v277,R.get(v447,R.num("2")),v448)),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v278,v464,v448)),R.call(v277,R.get(v447,R.num("2")),v448)),")") end
end
if R.bin("==",v449,"closure") then
do return R.call(v276,v447,v448) end
end
if R.bin("==",v449,"maplit") then
local v470 = R.get(v447,R.num("1"))
local v471 = R.get(v447,R.num("2"))
local v472 = R.get(v447,R.num("3"))
local v473 = R.list()
local v474 = R.num("0")
while R.bin("<",v474,R.call(P["len"],v471)) do
R.call(P["push_back"],v473,R.call(v278,R.get(v471,v474),v448))
R.call(P["push_back"],v473,R.call(v278,R.get(v472,v474),v448))
v474 = R.assign(v474,R.bin("+",v474,R.num("1")))
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.map(",R.call(v270,v470)),",{"),R.call(P["join"],v473,",")),"})") end
end
if R.bin("==",v449,"ifexpr") then
do return R.call(v282,v447,v448) end
end
if R.bin("==",v449,"matchexpr") then
do return R.call(v283,v447,v448) end
end
if R.bin("==",v449,"loopexpr") then
do return R.call(v284,v447,v448) end
end
if R.bin("==",v449,"unary") then
local v475 = R.get(v447,R.num("1"))
local v476 = R.call(v278,R.get(v447,R.num("2")),v448)
if (R.bin("==",v475,"not") or R.bin("==",v475,"!")) then
do return R.bin("+",R.bin("+","(not ",v476),")") end
end
if R.bin("==",v475,"-") then
do return R.bin("+",R.bin("+","R.neg(",v476),")") end
end
do return v476 end
end
if R.bin("==",v449,"binary") then
local v477 = R.get(v447,R.num("1"))
local v478 = R.call(v278,R.get(v447,R.num("2")),v448)
local v479 = R.call(v278,R.get(v447,R.num("3")),v448)
if (R.bin("==",v477,"and") or R.bin("==",v477,"&&")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v478)," and "),v479),")") end
end
if (R.bin("==",v477,"or") or R.bin("==",v477,"||")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v478)," or "),v479),")") end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.bin(",R.call(v270,v477)),", "),v478),", "),v479),")") end
end
do return "R.None" end

end
return R.None
end end
error("no matching clause for cg_expr") end)
v255["cg_expr"] = v278
v279 = R.fn("cg_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v480 = R.patternArg(A,K,0,"lines")
local v481 = R.patternArg(A,K,1,"stmts")
local v482 = R.patternArg(A,K,2,"level")
local v483 = R.patternArg(A,K,3,"ctx")

do
for v484 in R.iter(v481) do
if true then
local v485 = v484

R.call(v280,v480,v485,v482,v483)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_body") end)
v255["cg_body"] = v279
v280 = R.fn("cg_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v486 = R.patternArg(A,K,0,"lines")
local v487 = R.patternArg(A,K,1,"node")
local v488 = R.patternArg(A,K,2,"level")
local v489 = R.patternArg(A,K,3,"ctx")

do
local v490 = R.call(v274,v488)
local v491 = R.get(v487,R.num("0"))
if R.bin("==",v491,"decl") then
if R.bin("==",v488,R.num("0")) then
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v490,"v_"),R.get(v487,R.num("1")))," = "),R.call(v278,R.get(v487,R.num("2")),v489)))
else
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v490,"local v_"),R.get(v487,R.num("1")))," = "),R.call(v278,R.get(v487,R.num("2")),v489)))
end
elseif R.bin("==",v491,"destructure") then
R.call(P["push_back"],v486,R.bin("+",R.bin("+",v490,"local _destructure = "),R.call(v278,R.get(v487,R.num("2")),v489)))
local v492 = R.list()
local v493 = R.call(v287,R.get(v487,R.num("1")),"_destructure",v492,v489)
if R.bin("!=",R.get(v493,R.num("0")),"true") then
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v490,"if not ("),R.get(v493,R.num("0"))),") then error("),R.call(v270,"pattern match failed")),") end"))
end
for v494 in R.iter(R.get(v493,R.num("1"))) do
if true then
local v495 = v494

R.call(P["push_back"],v486,R.bin("+",v490,v495))
end end
elseif R.bin("==",v491,"labeled") then
R.call(P["push_back"],v486,R.bin("+",v490,"do"))
R.call(P["push_back"],v486,R.bin("+",v490,"    local unused = (function()"))
local v496 = R.call(v266,v489,R.get(v487,R.num("1")))
R.call(v279,v486,R.get(v487,R.num("2")),R.bin("+",v488,R.num("2")),v496)
R.call(P["push_back"],v486,R.bin("+",v490,"    end)()"))
R.call(P["push_back"],v486,R.bin("+",v490,"end"))
elseif R.bin("==",v491,"break_label") then
if R.call(v267,v489,R.get(v487,R.num("1"))) then
R.call(P["push_back"],v486,R.bin("+",v490,"do return end"))
else
R.call(v47["fail"],R.bin("+","unknown break label ",R.get(v487,R.num("1"))))
end
elseif R.bin("==",v491,"assign") then
local v497 = R.get(v487,R.num("1"))
if R.bin("==",R.get(v497,R.num("0")),"var") then
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v490,"v_"),R.get(v497,R.num("1")))," = "),R.call(v278,R.get(v487,R.num("2")),v489)))
elseif R.bin("==",R.get(v497,R.num("0")),"index") then
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v490,"R.set("),R.call(v278,R.get(v497,R.num("1")),v489)),", "),R.call(v278,R.get(v497,R.num("2")),v489)),", "),R.call(v278,R.get(v487,R.num("2")),v489)),")"))
else
R.call(v47["fail"],"unsupported assignment target")
end
elseif R.bin("==",v491,"expr") then
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",v490,"do local unused = "),R.call(v278,R.get(v487,R.num("1")),v489))," end"))
elseif R.bin("==",v491,"return") then
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",v490,"do return "),R.call(v278,R.get(v487,R.num("1")),v489))," end"))
elseif R.bin("==",v491,"break") then
R.call(P["push_back"],v486,R.bin("+",v490,"do break end"))
elseif R.bin("==",v491,"break_value") then
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",v490,"do _result = "),R.call(v278,R.get(v487,R.num("1")),v489)),"; break end"))
elseif R.bin("==",v491,"if") then
local v498 = R.get(v487,R.num("1"))
local v499 = R.get(v487,R.num("2"))
local v500 = true
for v501 in R.iter(v498) do
if true then
local v502 = v501

if v500 then
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",v490,"if "),R.call(v278,R.get(v502,R.num("0")),v489))," then"))
v500 = R.assign(v500,false)
else
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",v490,"elseif "),R.call(v278,R.get(v502,R.num("0")),v489))," then"))
end
R.call(v279,v486,R.get(v502,R.num("1")),R.bin("+",v488,R.num("1")),v489)
end end
if R.bin(">",R.call(P["len"],v499),R.num("0")) then
R.call(P["push_back"],v486,R.bin("+",v490,"else"))
R.call(v279,v486,v499,R.bin("+",v488,R.num("1")),v489)
end
R.call(P["push_back"],v486,R.bin("+",v490,"end"))
elseif R.bin("==",v491,"while") then
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",v490,"while "),R.call(v278,R.get(v487,R.num("1")),v489))," do"))
R.call(v279,v486,R.get(v487,R.num("2")),R.bin("+",v488,R.num("1")),v489)
R.call(P["push_back"],v486,R.bin("+",v490,"end"))
elseif R.bin("==",v491,"for") then
local v503 = R.call(v278,R.get(v487,R.num("2")),v489)
if (R.bin(">",R.call(P["len"],v487),R.num("4")) and R.get(v487,R.num("4"))) then
v503 = R.assign(v503,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v503),")"))
end
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",v490,"for _item in R.iter("),v503),") do"))
local v504 = R.list()
local v505 = R.call(v287,R.get(v487,R.num("1")),"_item",v504,v489)
if R.bin("!=",R.get(v505,R.num("0")),"true") then
R.call(P["push_back"],v486,R.bin("+",R.bin("+",R.bin("+",v490,"    if "),R.get(v505,R.num("0")))," then"))
for v506 in R.iter(R.get(v505,R.num("1"))) do
if true then
local v507 = v506

R.call(P["push_back"],v486,R.bin("+",R.bin("+",v490,"        "),v507))
end end
R.call(v279,v486,R.get(v487,R.num("3")),R.bin("+",v488,R.num("2")),v489)
R.call(P["push_back"],v486,R.bin("+",v490,"    end"))
else
for v508 in R.iter(R.get(v505,R.num("1"))) do
if true then
local v509 = v508

R.call(P["push_back"],v486,R.bin("+",R.bin("+",v490,"    "),v509))
end end
R.call(v279,v486,R.get(v487,R.num("3")),R.bin("+",v488,R.num("1")),v489)
end
R.call(P["push_back"],v486,R.bin("+",v490,"end"))
elseif R.bin("==",v491,"fun") then
do return R["None"] end
elseif R.bin("==",v491,"use") then
do return R["None"] end
else
R.call(v47["fail"],R.bin("+","unsupported statement ",v491))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_stmt") end)
v255["cg_stmt"] = v280
v281 = R.fn("cg_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v510 = R.patternArg(A,K,0,"lines")
local v511 = R.patternArg(A,K,1,"stmts")
local v512 = R.patternArg(A,K,2,"level")
local v513 = R.patternArg(A,K,3,"ctx")

do
local v514 = R.num("0")
while R.bin("<",v514,R.call(P["len"],v511)) do
if (R.bin("==",v514,R.bin("-",R.call(P["len"],v511),R.num("1"))) and R.bin("==",R.get(R.get(v511,v514),R.num("0")),"expr")) then
R.call(P["push_back"],v510,R.bin("+",R.bin("+",R.bin("+",R.call(v274,v512),"do return "),R.call(v278,R.get(R.get(v511,v514),R.num("1")),v513))," end"))
else
R.call(v280,v510,R.get(v511,v514),v512,v513)
end
v514 = R.assign(v514,R.bin("+",v514,R.num("1")))
end
R.call(P["push_back"],v510,R.bin("+",R.call(v274,v512),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_branch_body") end)
v255["cg_branch_body"] = v281
v282 = R.fn("cg_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v515 = R.patternArg(A,K,0,"node")
local v516 = R.patternArg(A,K,1,"ctx")

do
local v517 = R.list("(function()")
local v518 = R.get(v515,R.num("1"))
local v519 = R.get(v515,R.num("2"))
local v520 = true
for v521 in R.iter(v518) do
if true then
local v522 = v521

if v520 then
R.call(P["push_back"],v517,R.bin("+",R.bin("+","    if ",R.call(v278,R.get(v522,R.num("0")),v516))," then"))
v520 = R.assign(v520,false)
else
R.call(P["push_back"],v517,R.bin("+",R.bin("+","    elseif ",R.call(v278,R.get(v522,R.num("0")),v516))," then"))
end
R.call(v281,v517,R.get(v522,R.num("1")),R.num("2"),v516)
end end
if R.bin(">",R.call(P["len"],v519),R.num("0")) then
R.call(P["push_back"],v517,"    else")
R.call(v281,v517,v519,R.num("2"),v516)
end
R.call(P["push_back"],v517,"    end")
R.call(P["push_back"],v517,"    do return R.None end")
R.call(P["push_back"],v517,"end)()")
do return R.call(P["join"],v517,"\n") end

end
return R.None
end end
error("no matching clause for cg_if_expr") end)
v255["cg_if_expr"] = v282
v283 = R.fn("cg_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v523 = R.patternArg(A,K,0,"node")
local v524 = R.patternArg(A,K,1,"ctx")

do
local v525 = R.list("(function()")
local v526 = R.get(v523,R.num("1"))
local v527 = R.call(v278,R.get(v526,R.num("0")),v524)
if R.bin(">",R.call(P["len"],v526),R.num("1")) then
local v528 = R.list()
for v529 in R.iter(v526) do
if true then
local v530 = v529

R.call(P["push_back"],v528,R.call(v278,v530,v524))
end end
v527 = R.assign(v527,R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v528,", ")),")"))
end
R.call(P["push_back"],v525,R.bin("+","    local _match_val = ",v527))
for v531 in R.iter(R.get(v523,R.num("2"))) do
if true then
local v532 = v531

local v533 = R.get(v532,R.num("0"))
local v534 = R.get(v532,R.num("1"))
local v535 = R.get(v532,R.num("2"))
local v536 = R.list()
local v537 = R.call(v287,v533,"_match_val",v536,v524)
local v538 = R.get(v537,R.num("0"))
local v539 = R.get(v537,R.num("1"))
R.call(P["push_back"],v525,R.bin("+",R.bin("+","    if ",v538)," then"))
for v540 in R.iter(v539) do
if true then
local v541 = v540

R.call(P["push_back"],v525,R.bin("+","        ",v541))
end end
if R.bin(">",R.call(P["len"],v534),R.num("0")) then
R.call(P["push_back"],v525,R.bin("+",R.bin("+","        if ",R.call(v278,R.get(v534,R.num("0")),v524))," then"))
R.call(v281,v525,v535,R.num("3"),v524)
R.call(P["push_back"],v525,"        end")
else
R.call(v281,v525,v535,R.num("2"),v524)
end
R.call(P["push_back"],v525,"    end")
end end
R.call(P["push_back"],v525,"    do return R.None end")
R.call(P["push_back"],v525,"end)()")
do return R.call(P["join"],v525,"\n") end

end
return R.None
end end
error("no matching clause for cg_match_expr") end)
v255["cg_match_expr"] = v283
v284 = R.fn("cg_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v542 = R.patternArg(A,K,0,"node")
local v543 = R.patternArg(A,K,1,"ctx")

do
local v544 = R.list("(function()","    local _result = R.None")
local v545 = R.get(v542,R.num("1"))
local v546 = R.get(v542,R.num("2"))
local v547 = R.get(v542,R.num("3"))
local v548 = R.get(v542,R.num("4"))
local v549 = R.get(v542,R.num("5"))
if R.bin("==",v545,"while") then
R.call(P["push_back"],v544,R.bin("+",R.bin("+","    while ",R.call(v278,v546,v543))," do"))
R.call(v279,v544,v549,R.num("2"),v543)
R.call(P["push_back"],v544,"    end")
elseif R.bin("==",v545,"loop") then
R.call(P["push_back"],v544,"    while true do")
R.call(v279,v544,v549,R.num("2"),v543)
R.call(P["push_back"],v544,"    end")
else
local v550 = R.call(v278,v548,v543)
if R.bin("==",v545,"efor") then
v550 = R.assign(v550,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v550),")"))
end
R.call(P["push_back"],v544,R.bin("+",R.bin("+","    for _item in R.iter(",v550),") do"))
local v551 = R.list()
local v552 = R.call(v287,v547,"_item",v551,v543)
local v553 = R.get(v552,R.num("0"))
local v554 = R.get(v552,R.num("1"))
if R.bin("!=",v553,"true") then
R.call(P["push_back"],v544,R.bin("+",R.bin("+","        if ",v553)," then"))
for v555 in R.iter(v554) do
if true then
local v556 = v555

R.call(P["push_back"],v544,R.bin("+","            ",v556))
end end
R.call(v279,v544,v549,R.num("3"),v543)
R.call(P["push_back"],v544,"        end")
else
for v557 in R.iter(v554) do
if true then
local v558 = v557

R.call(P["push_back"],v544,R.bin("+","        ",v558))
end end
R.call(v279,v544,v549,R.num("2"),v543)
end
R.call(P["push_back"],v544,"    end")
end
R.call(P["push_back"],v544,"    do return _result end")
R.call(P["push_back"],v544,"end)()")
do return R.call(P["join"],v544,"\n") end

end
return R.None
end end
error("no matching clause for cg_loop_expr") end)
v255["cg_loop_expr"] = v284
v285 = R.fn("seen_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"seen","name"},false,false) then
local v559 = R.patternArg(A,K,0,"seen")
local v560 = R.patternArg(A,K,1,"name")

do
for v561 in R.iter(v559) do
if true then
local v562 = v561

if R.bin("==",R.get(v562,R.num("0")),v560) then
do return R.get(v562,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for seen_find") end)
v255["seen_find"] = v285
v286 = R.fn("pat_arg_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v563 = R.patternArg(A,K,0,"pat")

do
if R.bin("==",R.get(v563,R.num("0")),"pvar") then
do return R.call(v270,R.get(v563,R.num("1"))) end
end
do return "false" end

end
return R.None
end end
error("no matching clause for pat_arg_name") end)
v255["pat_arg_name"] = v286
v287 = R.fn("pat_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","val","seen","ctx"},false,false) then
local v564 = R.patternArg(A,K,0,"pat")
local v565 = R.patternArg(A,K,1,"val")
local v566 = R.patternArg(A,K,2,"seen")
local v567 = R.patternArg(A,K,3,"ctx")

do
local v568 = R.get(v564,R.num("0"))
if R.bin("==",v568,"pwild") then
do return R.list("true",R.list()) end
end
if R.bin("==",v568,"pvar") then
local v569 = R.get(v564,R.num("1"))
local v570 = R.call(v285,v566,v569)
if R.bin("!=",v570,"") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v565),", "),v570),")"),R.list()) end
end
R.call(P["push_back"],v566,R.list(v569,v565))
do return R.list("true",R.list(R.bin("+",R.bin("+",R.bin("+","local v_",v569)," = "),v565))) end
end
if R.bin("==",v568,"plit") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v565),", "),R.call(v278,R.get(v564,R.num("1")),v567)),")"),R.list()) end
end
if R.bin("==",v568,"pprefix") then
local v571 = R.call(v278,R.get(v564,R.num("1")),v567)
local v572 = R.call(v287,R.get(v564,R.num("2")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternAfter(",v565),", "),v571),")"),v566,v567)
local v573 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternPrefix(",v565),", "),v571),")")
if R.bin("!=",R.get(v572,R.num("0")),"true") then
v573 = R.assign(v573,R.bin("+",R.bin("+",v573," and "),R.get(v572,R.num("0"))))
end
do return R.list(v573,R.get(v572,R.num("1"))) end
end
if R.bin("==",v568,"plist") then
local v574 = R.get(v564,R.num("1"))
local v575 = R.get(v564,R.num("2"))
local v576 = R.list()
local v577 = R.list()
if R.bin(">",R.call(P["len"],v575),R.num("0")) then
R.call(P["push_back"],v576,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternList(",v565),", "),R.call(R["str"],R.call(P["len"],v574))),")"))
else
R.call(P["push_back"],v576,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v565),", "),R.call(v270,"List")),", "),R.call(R["str"],R.call(P["len"],v574))),")"))
end
R.call(P["push_back"],v576,R.bin("+",R.bin("+","R.patternShape(",v565),", false)"))
local v578 = R.num("0")
for v579 in R.iter(v574) do
if true then
local v580 = v579

local v581 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v565),", "),R.call(R["str"],v578)),")")
local v582 = R.call(v287,v580,v581,v566,v567)
if R.bin("!=",R.get(v582,R.num("0")),"true") then
R.call(P["push_back"],v576,R.get(v582,R.num("0")))
end
for v583 in R.iter(R.get(v582,R.num("1"))) do
if true then
local v584 = v583

R.call(P["push_back"],v577,v584)
end end
v578 = R.assign(v578,R.bin("+",v578,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v575),R.num("0")) then
local v585 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternRest(",v565),", "),R.call(R["str"],R.call(P["len"],v574))),")")
local v586 = R.call(v287,R.get(v575,R.num("0")),v585,v566,v567)
if R.bin("!=",R.get(v586,R.num("0")),"true") then
R.call(P["push_back"],v576,R.get(v586,R.num("0")))
end
for v587 in R.iter(R.get(v586,R.num("1"))) do
if true then
local v588 = v587

R.call(P["push_back"],v577,v588)
end end
end
do return R.list(R.call(P["join"],v576," and "),v577) end
end
if (R.bin("==",v568,"ptag") or R.bin("==",v568,"ptuple")) then
local v589 = "Tuple"
local v590 = false
if R.bin("==",v568,"ptag") then
v589 = R.assign(v589,R.get(v564,R.num("1")))
v590 = R.assign(v590,true)
end
local v591 = R.get(v564,R.num("1"))
if R.bin("==",v568,"ptag") then
v591 = R.assign(v591,R.get(v564,R.num("2")))
end
local v592 = R.list()
local v593 = R.list()
R.call(P["push_back"],v592,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v565),", "),R.call(v270,v589)),", "),R.call(R["str"],R.call(P["len"],v591))),")"))
if v590 then
R.call(P["push_back"],v592,R.bin("+",R.bin("+","R.patternShape(",v565),", true)"))
else
R.call(P["push_back"],v592,R.bin("+",R.bin("+","R.patternShape(",v565),", false)"))
end
local v594 = R.num("0")
for v595 in R.iter(v591) do
if true then
local v596 = v595

local v597 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v565),", "),R.call(R["str"],v594)),")")
local v598 = R.call(v287,v596,v597,v566,v567)
if R.bin("!=",R.get(v598,R.num("0")),"true") then
R.call(P["push_back"],v592,R.get(v598,R.num("0")))
end
for v599 in R.iter(R.get(v598,R.num("1"))) do
if true then
local v600 = v599

R.call(P["push_back"],v593,v600)
end end
v594 = R.assign(v594,R.bin("+",v594,R.num("1")))
end end
do return R.list(R.call(P["join"],v592," and "),v593) end
end
if R.bin("==",v568,"pmap") then
local v601 = R.get(v564,R.num("1"))
local v602 = R.get(v564,R.num("2"))
local v603 = R.get(v564,R.num("3"))
local v604 = R.list()
local v605 = R.list()
R.call(P["push_back"],v604,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternMap(",v565),", "),R.call(v270,v601)),")"))
local v606 = R.num("0")
while R.bin("<",v606,R.call(P["len"],v602)) do
local v607 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v565),", "),R.call(v278,R.get(v602,v606),v567)),")")
R.call(P["push_back"],v604,R.bin("+",v607," ~= nil"))
local v608 = R.call(v287,R.get(v603,v606),v607,v566,v567)
if R.bin("!=",R.get(v608,R.num("0")),"true") then
R.call(P["push_back"],v604,R.get(v608,R.num("0")))
end
for v609 in R.iter(R.get(v608,R.num("1"))) do
if true then
local v610 = v609

R.call(P["push_back"],v605,v610)
end end
v606 = R.assign(v606,R.bin("+",v606,R.num("1")))
end
do return R.list(R.call(P["join"],v604," and "),v605) end
end
do return R.list("true",R.list()) end

end
return R.None
end end
error("no matching clause for pat_code") end)
v255["pat_code"] = v287
v288 = R.fn("cg_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","clause","level","ctx"},false,false) then
local v611 = R.patternArg(A,K,0,"lines")
local v612 = R.patternArg(A,K,1,"clause")
local v613 = R.patternArg(A,K,2,"level")
local v614 = R.patternArg(A,K,3,"ctx")

do
local v615 = R.get(v612,R.num("0"))
local v616 = R.get(v612,R.num("2"))
local v617 = R.get(v612,R.num("3"))
local v618 = R.list()
for v619 in R.iter(v615) do
if true then
local v620 = v619

R.call(P["push_back"],v618,R.call(v286,v620))
end end
local v621 = R.bin("+",R.bin("+","{",R.call(P["join"],v618,", ")),"}")
local v622 = R.list()
local v623 = R.list()
local v624 = R.list()
R.call(P["push_back"],v622,R.bin("+",R.bin("+","R.patternArgs(A,K,",v621),",false,false)"))
local v625 = R.num("0")
for v626 in R.iter(v615) do
if true then
local v627 = v626

local v628 = R.call(v286,v627)
local v629 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v625)),", "),v628),")")
local v630 = R.call(v287,v627,v629,v624,v614)
if R.bin("!=",R.get(v630,R.num("0")),"true") then
R.call(P["push_back"],v622,R.get(v630,R.num("0")))
end
for v631 in R.iter(R.get(v630,R.num("1"))) do
if true then
local v632 = v631

R.call(P["push_back"],v623,v632)
end end
v625 = R.assign(v625,R.bin("+",v625,R.num("1")))
end end
local v633 = R.call(v274,v613)
local v634 = R.call(v274,R.bin("+",v613,R.num("1")))
local v635 = R.call(v274,R.bin("+",v613,R.num("2")))
R.call(P["push_back"],v611,R.bin("+",v633,"do"))
R.call(P["push_back"],v611,R.bin("+",v634,"local G={}"))
R.call(P["push_back"],v611,R.bin("+",R.bin("+",R.bin("+",v634,"if "),R.call(P["join"],v622," and "))," then"))
for v636 in R.iter(v623) do
if true then
local v637 = v636

R.call(P["push_back"],v611,R.bin("+",v635,v637))
end end
if R.bin(">",R.call(P["len"],v616),R.num("0")) then
R.call(P["push_back"],v611,R.bin("+",R.bin("+",R.bin("+",v635,"if "),R.call(v278,R.get(v616,R.num("0")),v614))," then"))
R.call(v279,v611,v617,R.bin("+",v613,R.num("3")),v614)
R.call(P["push_back"],v611,R.bin("+",R.call(v274,R.bin("+",v613,R.num("3"))),"do return R.None end"))
R.call(P["push_back"],v611,R.bin("+",v635,"end"))
else
R.call(v279,v611,v617,R.bin("+",v613,R.num("2")),v614)
R.call(P["push_back"],v611,R.bin("+",v635,"do return R.None end"))
end
R.call(P["push_back"],v611,R.bin("+",v634,"end"))
R.call(P["push_back"],v611,R.bin("+",v633,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_clause") end)
v255["cg_clause"] = v288
v289 = R.fn("cg_wrappers",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","name","clause","level","ctx"},false,false) then
local v638 = R.patternArg(A,K,0,"lines")
local v639 = R.patternArg(A,K,1,"name")
local v640 = R.patternArg(A,K,2,"clause")
local v641 = R.patternArg(A,K,3,"level")
local v642 = R.patternArg(A,K,4,"ctx")

do
local v643 = R.get(v640,R.num("0"))
local v644 = R.get(v640,R.num("1"))
local v645 = R.call(P["len"],v643)
local v646 = R.neg(R.num("1"))
local v647 = R.num("0")
while R.bin("<",v647,v645) do
if (R.bin(">",R.call(P["len"],R.get(v644,v647)),R.num("0")) and R.bin("<",v646,R.num("0"))) then
v646 = R.assign(v646,v647)
end
v647 = R.assign(v647,R.bin("+",v647,R.num("1")))
end
if R.bin("<",v646,R.num("0")) then
do return R["None"] end
end
local v648 = v646
while R.bin("<",v648,v645) do
local v649 = R.list()
local v650 = R.num("0")
while R.bin("<",v650,v648) do
R.call(P["push_back"],v649,R.call(v286,R.get(v643,v650)))
v650 = R.assign(v650,R.bin("+",v650,R.num("1")))
end
local v651 = R.bin("+",R.bin("+","{",R.call(P["join"],v649,", ")),"}")
local v652 = R.list()
local v653 = R.list()
local v654 = R.list()
R.call(P["push_back"],v652,R.bin("+",R.bin("+","R.patternArgs(A,K,",v651),",false,false)"))
v650 = R.assign(v650,R.num("0"))
while R.bin("<",v650,v648) do
local v655 = R.call(v286,R.get(v643,v650))
local v656 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v650)),", "),v655),")")
local v657 = R.call(v287,R.get(v643,v650),v656,v654,v642)
if R.bin("!=",R.get(v657,R.num("0")),"true") then
R.call(P["push_back"],v652,R.get(v657,R.num("0")))
end
for v658 in R.iter(R.get(v657,R.num("1"))) do
if true then
local v659 = v658

R.call(P["push_back"],v653,v659)
end end
v650 = R.assign(v650,R.bin("+",v650,R.num("1")))
end
local v660 = R.call(v274,v641)
local v661 = R.call(v274,R.bin("+",v641,R.num("1")))
local v662 = R.call(v274,R.bin("+",v641,R.num("2")))
R.call(P["push_back"],v638,R.bin("+",v660,"do"))
R.call(P["push_back"],v638,R.bin("+",v661,"local G={}"))
R.call(P["push_back"],v638,R.bin("+",R.bin("+",R.bin("+",v661,"if "),R.call(P["join"],v652," and "))," then"))
for v663 in R.iter(v653) do
if true then
local v664 = v663

R.call(P["push_back"],v638,R.bin("+",v662,v664))
end end
local v665 = R.list()
v650 = R.assign(v650,R.num("0"))
while R.bin("<",v650,v648) do
local v666 = R.call(v286,R.get(v643,v650))
R.call(P["push_back"],v665,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v650)),", "),v666),")"))
v650 = R.assign(v650,R.bin("+",v650,R.num("1")))
end
local v667 = v648
while R.bin("<",v667,v645) do
local v668 = R.get(v643,v667)
if R.bin("!=",R.get(v668,R.num("0")),"pvar") then
R.call(v47["fail"],"default parameter must be a simple name")
end
local v669 = R.get(v668,R.num("1"))
local v670 = R.call(v278,R.get(R.get(v644,v667),R.num("0")),v642)
R.call(P["push_back"],v638,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v662,"local v_"),v669)," = "),v670))
R.call(P["push_back"],v665,R.bin("+","v_",v669))
v667 = R.assign(v667,R.bin("+",v667,R.num("1")))
end
local v671 = R.bin("+","R.call(",v639)
if R.bin(">",R.call(P["len"],v665),R.num("0")) then
v671 = R.assign(v671,R.bin("+",R.bin("+",v671,", "),R.call(P["join"],v665,", ")))
end
v671 = R.assign(v671,R.bin("+",v671,")"))
R.call(P["push_back"],v638,R.bin("+",R.bin("+",R.bin("+",v662,"do return "),v671)," end"))
R.call(P["push_back"],v638,R.bin("+",v661,"end"))
R.call(P["push_back"],v638,R.bin("+",v660,"end"))
v648 = R.assign(v648,R.bin("+",v648,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_wrappers") end)
v255["cg_wrappers"] = v289
v290 = R.fn("clause_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","clause"},false,false) then
local v672 = R.patternArg(A,K,0,"ctx")
local v673 = R.patternArg(A,K,1,"clause")

do
local v674 = R.list()
for v675 in R.iter(R.get(v673,R.num("0"))) do
if true then
local v676 = v675

R.call(v262,v676,v674)
end end
for v677 in R.iter(R.get(v673,R.num("1"))) do
if true then
local v678 = v677

if R.bin(">",R.call(P["len"],v678),R.num("0")) then
R.call(v263,R.get(v678,R.num("0")),v674)
end
end end
R.call(v264,R.get(v673,R.num("3")),v674)
do return R.call(v265,v672,v674) end

end
return R.None
end end
error("no matching clause for clause_ctx") end)
v255["clause_ctx"] = v290
v291 = R.fn("cg_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","prefix","ctx"},false,false) then
local v679 = R.patternArg(A,K,0,"lines")
local v680 = R.patternArg(A,K,1,"node")
local v681 = R.patternArg(A,K,2,"prefix")
local v682 = R.patternArg(A,K,3,"ctx")

do
local v683 = R.get(v680,R.num("1"))
local v684 = R.get(v680,R.num("2"))
local v685 = R.bin("+",v681,v683)
R.call(P["push_back"],v679,R.bin("+",R.bin("+",R.bin("+",v685," = R.fn("),R.call(v270,v683)),", function(...) local A,K=R.args(...)"))
for v686 in R.iter(v684) do
if true then
local v687 = v686

local v688 = R.call(v290,v682,v687)
R.call(v288,v679,v687,R.num("1"),v688)
end end
for v689 in R.iter(v684) do
if true then
local v690 = v689

local v691 = R.call(v290,v682,v690)
R.call(v289,v679,v685,v690,R.num("1"),v691)
end end
R.call(P["push_back"],v679,R.bin("+",R.bin("+","    error(",R.call(v270,R.bin("+","no matching clause for ",v683))),")"))
R.call(P["push_back"],v679,"end)")
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun") end)
v255["cg_fun"] = v291
v292 = R.fn("gen_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","ctx"},false,false) then
local v692 = R.patternArg(A,K,0,"stmts")
local v693 = R.patternArg(A,K,1,"ctx")

do
R.set(v693,R.num("0"),R.list())
for v694 in R.iter(v692) do
if true then
local v695 = v694

if R.bin("==",R.get(v695,R.num("0")),"fun") then
R.call(P["push_back"],R.get(v693,R.num("0")),R.get(v695,R.num("1")))
end
end end
local v696 = R.list()
local v697 = R.list()
for v698 in R.iter(v692) do
if true then
local v699 = v698

if R.bin("==",R.get(v699,R.num("0")),"decl") then
R.call(v261,v697,R.get(v699,R.num("1")))
elseif R.bin("==",R.get(v699,R.num("0")),"destructure") then
R.call(v262,R.get(v699,R.num("1")),v697)
end
end end
for v700 in R.iter(v697) do
if true then
local v701 = v700

R.call(P["push_back"],v696,R.bin("+","local v_",v701))
end end
for v702 in R.iter(R.get(v693,R.num("3"))) do
if true then
local v703 = v702

local v704 = R.get(v703,R.num("0"))
local v705 = R.get(v703,R.num("1"))
R.set(v693,R.num("4"),R.list())
R.set(v693,R.num("5"),R.list())
R.call(v264,v705,R.get(v693,R.num("5")))
for v706 in R.iter(v705) do
if true then
local v707 = v706

if R.bin("==",R.get(v707,R.num("0")),"fun") then
R.call(P["push_back"],R.get(v693,R.num("4")),R.list(R.get(v707,R.num("1")),R.bin("+",R.bin("+",R.bin("+","simp_",v704),"__"),R.get(v707,R.num("1")))))
end
end end
for v708 in R.iter(v705) do
if true then
local v709 = v708

if R.bin("==",R.get(v709,R.num("0")),"fun") then
R.call(v291,v696,v709,R.bin("+",R.bin("+","simp_",v704),"__"),v693)
end
end end
R.set(v693,R.num("4"),R.list())
end end
R.set(v693,R.num("5"),R.list())
R.call(v264,v692,R.get(v693,R.num("5")))
for v710 in R.iter(v692) do
if true then
local v711 = v710

if R.bin("==",R.get(v711,R.num("0")),"fun") then
R.call(v291,v696,v711,"simp_",v693)
else
R.call(v280,v696,v711,R.num("0"),v693)
end
end end
do return R.call(P["join"],v696,"\n") end

end
return R.None
end end
error("no matching clause for gen_program") end)
v255["gen_program"] = v292
local v712 = {__module=true}
local v713
local v714
local v715
local v716
local v717
v713 = R.fn("module_loaded",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v718 = R.patternArg(A,K,0,"root")
local v719 = R.patternArg(A,K,1,"ctx")

do
for v720 in R.iter(R.get(v719,R.num("3"))) do
if true then
local v721 = v720

if R.bin("==",R.get(v721,R.num("0")),v718) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loaded") end)
v712["module_loaded"] = v713
v714 = R.fn("module_function_names",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v722 = R.patternArg(A,K,0,"root")
local v723 = R.patternArg(A,K,1,"ctx")

do
for v724 in R.iter(R.get(v723,R.num("2"))) do
if true then
local v725 = v724

if R.bin("==",R.get(v725,R.num("0")),v722) then
do return R.get(v725,R.num("1")) end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for module_function_names") end)
v712["module_function_names"] = v714
v715 = R.fn("add_import",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","member","ctx"},false,false) then
local v726 = R.patternArg(A,K,0,"root")
local v727 = R.patternArg(A,K,1,"member")
local v728 = R.patternArg(A,K,2,"ctx")

do
local v729 = R.call(v714,v726,v728)
if (not R.call(v255["in_list"],v729,v727)) then
R.call(v47["fail"],R.bin("+",R.bin("+",R.bin("+","unknown module member ",v726),"."),v727))
end
R.call(P["push_back"],R.get(v728,R.num("1")),R.list(v727,R.bin("+",R.bin("+",R.bin("+","simp_",v726),"__"),v727)))
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_import") end)
v712["add_import"] = v715
v716 = R.fn("load_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir","ctx"},false,false) then
local v730 = R.patternArg(A,K,0,"root")
local v731 = R.patternArg(A,K,1,"dir")
local v732 = R.patternArg(A,K,2,"ctx")

do
if R.call(v713,v730,v732) then
do return R["None"] end
end
local v733 = R.bin("+",R.bin("+",R.bin("+",v731,"/"),v730),".simp")
local v734 = R.call(P["unwrap"],R.call(P["read_file"],v733))
local v735 = R.call(v1["lex"],v734)
local v736 = R.list(v735,R.num("0"),false,R.list())
local v737 = R.call(v47["parse_program"],v736)
local v738 = R.list()
for v739 in R.iter(v737) do
if true then
local v740 = v739

if R.bin("==",R.get(v740,R.num("0")),"fun") then
R.call(P["push_back"],v738,R.get(v740,R.num("1")))
end
end end
R.call(P["push_back"],R.get(v732,R.num("3")),R.list(v730,v737))
R.call(P["push_back"],R.get(v732,R.num("2")),R.list(v730,v738))
R.call(v717,v737,v731,v732)
do return R["None"] end

end
return R.None
end end
error("no matching clause for load_module") end)
v712["load_module"] = v716
v717 = R.fn("resolve_uses",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx"},false,false) then
local v741 = R.patternArg(A,K,0,"stmts")
local v742 = R.patternArg(A,K,1,"dir")
local v743 = R.patternArg(A,K,2,"ctx")

do
for v744 in R.iter(v741) do
if true then
local v745 = v744

if R.bin("==",R.get(v745,R.num("0")),"use") then
local v746 = R.get(v745,R.num("1"))
local v747 = R.get(v745,R.num("2"))
local v748 = R.get(v745,R.num("3"))
R.call(v716,v746,v742,v743)
if R.bin("==",v747,"all") then
local v749 = R.call(v714,v746,v743)
for v750 in R.iter(v749) do
if true then
local v751 = v750

R.call(P["push_back"],R.get(v743,R.num("1")),R.list(v751,R.bin("+",R.bin("+",R.bin("+","simp_",v746),"__"),v751)))
end end
elseif (R.bin("==",v747,"group") or R.bin("==",v747,"member")) then
for v752 in R.iter(v748) do
if true then
local v753 = v752

R.call(v715,v746,v753,v743)
end end
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses") end)
v712["resolve_uses"] = v717
local v754 = {__module=true}
local v755
v755 = R.fn("runtime_bundle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","local R = {}\ndo\nlocal unpack = table.unpack or unpack\nlocal function pack(...) return {n = select('#', ...), ...} end\nlocal atoms = {}\nfunction R.atom(name)\n    if not atoms[name] then atoms[name] = {kind='Atom', name=name} end\n    return atoms[name]\nend\nfunction R.list(...) return {kind='List', ...} end\nfunction R.tuple(...) return {kind='Tuple', ...} end\nR.None = {kind='None', tag=true}\nfunction R.tag(name, ...)\n    if name == 'None' and select('#', ...) == 0 then return R.None end\n    return {kind=name, tag=true, ...}\nend\nfunction R.Ok(...) return R.tag('Ok', ...) end\nfunction R.Err(...) return R.tag('Err', ...) end\nfunction R.Some(...) return R.tag('Some', ...) end\n\n-- Numeric hooks are installed by the next chunk, not at runtime initialization.\nlocal function numeric(v) return R.numeric and R.numeric(v) or type(v)=='number' end\nlocal function less(a,b)\n    if R.compare and numeric(a) and numeric(b) then return R.compare(a,b)<0 end\n    return a<b\nend\nlocal function add(a,b)\n    if R.arith and numeric(a) and numeric(b) then return R.arith('+',a,b) end\n    return a+b\nend\nlocal function key(k)\n    if numeric(k) then return 'n' .. (R.numberKey and R.numberKey(k) or tostring(k)) end\n    if type(k)=='string' then return 's' .. k end\n    return k\nend\nlocal function index(i)\n    if type(i) ~= 'number' and numeric(i) then i = tonumber(R.numberKey(i)) end\n    assert(type(i)=='number' and i >= 0 and i % 1 == 0, 'expected nonnegative integer index')\n    return i\nend\n-- Keep index arithmetic separate: clx otherwise evaluates it for nonnumeric map keys.\nfunction R.offset(k) return index(k)+1 end\nfunction R.map(name, flat)\n    if type(name) ~= 'string' then return R.transform(name, flat) end\n    local m = {kind=name=='' and 'Map' or name, entries={}, order={}}\n    assert(#flat % 2 == 0, 'expected key/value pairs')\n    for i=1,#flat,2 do R.set(m, flat[i], flat[i+1]) end\n    return m\nend\nfunction R.get(o, k)\n    if type(o)=='string' then\n        local i = R.offset(k)\n        if i <= #o then return o:sub(i,i) end\n        return nil\n    end\n    if o.entries then\n        local e = o.entries[key(k)]\n        if e then return e.value end\n        return nil\n    end\n    if numeric(k) then return o[R.offset(k)] end\n    return o[k]\nend\nfunction R.set(o, k, v)\n    assert(v ~= nil, 'use None instead of nil')\n    if o.entries then\n        local id = key(k)\n        local e = o.entries[id]\n        if not e then\n            e = {key=k}\n            o.entries[id], o.order[#o.order+1] = e, e\n        end\n        e.value = v\n    else\n        local i = R.offset(k)\n        assert(o.kind=='List' and i <= #o, 'invalid list assignment')\n        o[i] = v\n    end\n    return v\nend\nfunction R.len(o) return type(o)=='table' and o.order and #o.order or #o end\nR.size = R.len\nfunction R.empty(o) return R.len(o)==0 end\nfunction R.is(o, kind, n)\n    return type(o)=='table' and o.kind==kind and (n==nil or R.len(o)==n)\nend\nlocal function equal(a,b,seen)\n    if rawequal(a,b) then return true end\n    if numeric(a) or numeric(b) then return numeric(a) and numeric(b) and key(a)==key(b) end\n    if type(a)~='table' or type(b)~='table' or not a.kind or a.kind~=b.kind then return false end\n    if a.tag~=b.tag or (not a.entries)~=(not b.entries) then return false end\n    if not (a.entries or a.tag or a.kind=='List' or a.kind=='Tuple') then return false end\n    if R.len(a)~=R.len(b) then return false end\n    if seen[a] and seen[a][b] then return true end\n    seen[a] = seen[a] or {}\n    seen[a][b] = true\n    if a.entries then\n        for id,e in pairs(a.entries) do\n            if not b.entries[id] or not equal(e.value,b.entries[id].value,seen) then return false end\n        end\n    else\n        for i=1,#a do if not equal(a[i],b[i],seen) then return false end end\n    end\n    return true\nend\nfunction R.eq(a,b) return equal(a,b,{}) end\nlocal function render(v,active)\n    if numeric(v) then return R.numberKey(v) end\n    if type(v)~='table' or not v.kind then return tostring(v) end\n    if active[v] then return '...' end\n    active[v] = true\n    local parts, left, right = {}, '(', ')'\n    if v.entries then\n        left, right = (v.kind=='Map' and '' or v.kind)..'{', '}'\n        for i,e in ipairs(v.order) do parts[i]=render(e.key,active)..': '..render(e.value,active) end\n    else\n        if v.tag then\n            left = v.kind..'('\n            if #v==0 then left,right=v.kind,'' end\n        elseif v.kind=='List' then left,right='[',']'\n        elseif v.kind=='Atom' then left,right='@'..v.name,''\n        elseif v.kind~='Tuple' then left,right='<'..v.kind..'>','' end\n        for i=1,#v do parts[i]=render(v[i],active) end\n    end\n    active[v]=nil\n    return left..table.concat(parts,', ')..right\nend\nfunction R.str(v) return render(v,{}) end\nfunction R.print(...)\n    local out = {}\n    for i=1,select('#',...) do out[i]=R.str(select(i,...)) end\n    print(table.concat(out,' '))\nend\n\nlocal tasks,current={},nil\nfunction R.generator(fn)\n    -- Capture a stable frame, not a parameter slot reused by clx on suspension.\n    local state={fn=fn}\n    local co = coroutine.create(function() state.fn(coroutine.yield) end)\n    return {kind='Generator', nextValue=function()\n        if coroutine.status(co)=='dead' then return nil end\n        while true do\n            local ok,v = coroutine.resume(co)\n            if not ok then error(v,0) end\n            if coroutine.status(co)=='dead' then return nil end\n            if not (current and current.wait) then return v end\n            -- Forward scheduler suspension through nested generator frames.\n            coroutine.yield()\n        end\n    end}\nend\nfunction R.iter(o)\n    if type(o)=='function' then return o end\n    if type(o)=='string' then return o:gmatch('.') end\n    if o.nextValue then return o.nextValue end\n    local i=0\n    return function()\n        i=i+1\n        if o.entries then\n            local e=o.order[i]\n            if e then return R.tuple(e.key,e.value) end\n            return nil\n        end\n        return o[i]\n    end\nend\nfunction R.enumerate(o,start)\n    return R.generator(function(emit)\n        local i=start or 0\n        for x in R.iter(o) do emit(R.tuple(i,x)); i=i+1 end\n    end)\nend\nfunction R.range(first,last,step)\n    if last==nil then first,last=0,first end\n    step=step or 1\n    assert(not R.eq(step,0),'zero range step')\n    return R.generator(function(emit)\n        local i, up=first,less(0,step)\n        while (up and less(i,last)) or (not up and less(last,i)) do\n            emit(i)\n            i=add(i,step)\n        end\n    end)\nend\nfunction R.collect(o)\n    local a=R.list()\n    for x in R.iter(o) do a[#a+1]=x end\n    return a\nend\nfunction R.transform(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then return R.Some(f(o[1])) end\n    if R.is(o,'Ok',1) then return R.Ok(f(o[1])) end\n    if R.is(o,'Err',1) then return o end\n    local a=R.list()\n    for x in R.iter(o) do R.push_back(a,f(x)) end\n    return a\nend\nfunction R.filter(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then if f(o[1]) then return o end return R.None end\n    local a=R.list()\n    for x in R.iter(o) do if f(x) then a[#a+1]=x end end\n    return a\nend\nfunction R.reduce(o,f,init)\n    local acc=init\n    for x in R.iter(o) do\n        if acc==nil then acc=x else acc=f(acc,x) end\n    end\n    return acc\nend\nfunction R.fold(o,init,f) return R.reduce(o,f,init) end\nfunction R.for_each(o,f) for x in R.iter(o) do f(x) end end\nR.foreach=R.for_each\nfunction R.any(o,f) for x in R.iter(o) do if f(x) then return true end end return false end\nfunction R.all(o,f) for x in R.iter(o) do if not f(x) then return false end end return true end\nfunction R.sum(o) return R.reduce(o,add,0) end\nfunction R.zip(a,b)\n    if a==R.None or R.is(a,'Some',1) or b==R.None or R.is(b,'Some',1) then\n        if R.is(a,'Some',1) and R.is(b,'Some',1) then return R.Some(R.tuple(a[1],b[1])) end\n        return R.None\n    end\n    local nextB=R.iter(b)\n    local out=R.list()\n    for x in R.iter(a) do\n        local y=nextB()\n        if y==nil then break end\n        out[#out+1]=R.tuple(x,y)\n    end\n    return out\nend\nfunction R.keys(m) return R.transform(m,function(p) return p[1] end) end\nfunction R.values(m) return R.transform(m,function(p) return p[2] end) end\n\n-- Vector capacity is a logical high-water mark; Lua manages physical storage.\nlocal function bound(a,i)\n    i=index(i)\n    assert(i<=#a,'index out of bounds')\n    return i\nend\nfunction R.at(a,i)\n    local v=R.get(a,i)\n    assert(v~=nil,'index out of bounds')\n    return v\nend\nfunction R.front(a) return R.at(a,0) end\nfunction R.back(a) return R.at(a,#a-1) end\nfunction R.capacity(a) return math.max(#a,a.cap or 0) end\nfunction R.reserve(a,n) a.cap=math.max(R.capacity(a),index(n)); return a end\nfunction R.shrink_to_fit(a) a.cap=#a; return a end\nfunction R.insert(a,i,v)\n    assert(v~=nil,'cannot insert nil')\n    table.insert(a,bound(a,i)+1,v)\n    return a\nend\nfunction R.push_back(a,v) return R.insert(a,#a,v) end\nfunction R.push_front(a,v) return R.insert(a,0,v) end\nR.push,R.append,R.emplace_back=R.push_back,R.push_back,R.push_back\nfunction R.remove(a,i)\n    R.reserve(a,#a)\n    R.at(a,i)\n    return table.remove(a,index(i)+1)\nend\nfunction R.pop_back(a) return R.remove(a,#a-1) end\nfunction R.pop_front(a) return R.remove(a,0) end\nR.pop=R.pop_back\nfunction R.erase(a,i,j)\n    if a.entries then\n        local id=key(i)\n        for p,e in ipairs(a.order) do\n            if e==a.entries[id] then table.remove(a.order,p); a.entries[id]=nil; break end\n        end\n        return a\n    end\n    i=bound(a,i)\n    j=bound(a,j or i+1)\n    assert(j>=i,'reversed erase range')\n    R.reserve(a,#a)\n    for p=i+1,#a do a[p]=a[p+j-i] end\n    return a\nend\nfunction R.clear(a)\n    if a.entries then a.entries,a.order={},{}; return a end\n    return R.erase(a,0,#a)\nend\nfunction R.resize(a,n,v)\n    n=index(n)\n    if n<#a then return R.erase(a,n,#a) end\n    if v==nil then v=R.None end\n    for i=#a+1,n do a[i]=v end\n    return a\nend\nfunction R.extend(a,b)\n    if a==b then b=R.collect(b) end\n    for x in R.iter(b) do a[#a+1]=x end\n    return a\nend\nfunction R.assign(a,b,v)\n    if a==b then return a end\n    R.clear(a)\n    if numeric(b) then return R.resize(a,b,v) end\n    return R.extend(a,b)\nend\nfunction R.slice(a,i,j)\n    if type(a)=='string' then\n        local n=#a\n        i=index(i or 0); j=index(j or n)\n        assert(j<=n,'string slice out of bounds')\n        assert(j>=i,'reversed string slice range')\n        return a:sub(i+1,j)\n    end\n    local out=R.list()\n    for p=bound(a,i or 0)+1,bound(a,j or #a) do out[#out+1]=a[p] end\n    return out\nend\nfunction R.swap(a,i,j)\n    if j==nil then\n        local tmp=R.collect(a)\n        R.assign(a,i); R.assign(i,tmp)\n    else\n        local x,y=R.at(a,i),R.at(a,j)\n        R.set(a,i,y); R.set(a,j,x)\n    end\n    return a\nend\nfunction R.reverse(a)\n    for i=1,math.floor(#a/2) do local j=#a-i+1; a[i],a[j]=a[j],a[i] end\n    return a\nend\nfunction R.sort(a,f)\n    if f then table.sort(a,function(x,y) return f(x,y) end) else table.sort(a,less) end\n    return a\nend\nfunction R.sorted(o,f) return R.sort(R.collect(o),f) end\nfunction R.find_if(o,f)\n    local i=0\n    for x in R.iter(o) do if f(x) then return i end; i=i+1 end\n    return -1\nend\nfunction R.find(o,v) return R.find_if(o,function(x) return R.eq(x,v) end) end\nfunction R.contains(o,v)\n    if type(o)=='string' then return type(v)=='string' and o:find(v,1,true)~=nil end\n    if type(o)=='table' and o.entries then return o.entries[key(v)]~=nil end\n    return R.find(o,v)~=-1\nend\nfunction R.count(o,v)\n    local n=0\n    for x in R.iter(o) do if R.eq(x,v) then n=n+1 end end\n    return n\nend\n\n-- FIFO queues with constant-time removal of losing select cases.\nlocal function push(q,node)\n    node.prev,node.owner=q.last,q\n    if q.last then q.last.next=node else q.first=node end\n    q.last=node\nend\nlocal function unlink(node)\n    local q=node.owner\n    if node.prev then node.prev.next=node.next else q.first=node.next end\n    if node.next then node.next.prev=node.prev else q.last=node.prev end\n    node.prev,node.next,node.owner=nil,nil,nil\nend\nlocal function cancel(w)\n    for _,node in ipairs(w) do unlink(node) end\nend\nlocal function register(w,q,i,v)\n    local node={waiter=w,i=i,value=v}\n    w[#w+1]=node\n    push(q,node)\nend\nlocal function wake(node,value,err)\n    local w=node.waiter\n    cancel(w)\n    w.i,w.value,w.err=node.i,value,err\n    if w.task then push(tasks,w.task) end\nend\nlocal function tick()\n    local t=tasks.first\n    unlink(t)\n    current=t\n    local result=pack(coroutine.resume(t.co))\n    current=nil\n    if coroutine.status(t.co)=='dead' then\n        t.result=result\n        while t.joiners.first do wake(t.joiners.first) end\n    elseif not t.wait then push(tasks,t) end\nend\nlocal function park(w)\n    if current then\n        -- Generator frames forward this suspension to the task coroutine.\n        current.wait=w\n        coroutine.yield()\n        current.wait=nil\n    else\n        while not w.i do\n            if not tasks.first then\n                cancel(w)\n                error('cooperative scheduler deadlock')\n            end\n            tick()\n        end\n    end\n    if w.err then error(w.err,0) end\n    return w.i,w.value\nend\nfunction R.spawn(fn,...)\n    local args=pack(...)\n    args.fn=fn\n    local t={kind='Task',joiners={},co=coroutine.create(function() return args.fn(unpack(args,1,args.n)) end)}\n    push(tasks,t)\n    return t\nend\nfunction R.join(t)\n    if not t.result then\n        local w={task=current}\n        register(w,t.joiners,1)\n        park(w)\n    end\n    local r=t.result\n    if not r[1] then error(r[2],0) end\n    return unpack(r,2,r.n)\nend\nfunction R.yield(...)\n    local co,main=coroutine.running()\n    if co and not main then return coroutine.yield(...) end\n    if tasks.first then tick() end\nend\nfunction R.channel(cap)\n    return {kind='Channel',limit=cap and index(cap) or math.huge,head=1,tail=0,queue={},send={},recv={}}\nend\nfunction R.chan(n) return R.channel(n or 0) end\nlocal function buffer(c,v)\n    c.tail=c.tail+1\n    c.queue[c.tail]=v\nend\nlocal function trySend(c,v)\n    assert(not c.closed,'closed channel')\n    if c.recv.first then wake(c.recv.first,v)\n    elseif c.tail-c.head+1<c.limit then buffer(c,v)\n    else return false end\n    return true\nend\nlocal function tryRecv(c)\n    local sender=c.send.first\n    if c.head<=c.tail then\n        local v=c.queue[c.head]\n        c.queue[c.head],c.head=nil,c.head+1\n        -- Reserve the freed slot before another sender can overtake this one.\n        if sender then buffer(c,sender.value); wake(sender) end\n        return true,v\n    end\n    if sender then wake(sender); return true,sender.value end\n    return c.closed,nil\nend\nfunction R.send(c,v)\n    assert(v~=nil,'cannot send nil')\n    if not trySend(c,v) then\n        local w={task=current}\n        register(w,c.send,1,v)\n        park(w)\n    end\nend\nfunction R.recv(c)\n    local ok,v=tryRecv(c)\n    if ok then return v end\n    local w={task=current}\n    register(w,c.recv,1)\n    local _,value=park(w)\n    return value\nend\nR.receive=R.recv\nfunction R.select(cases,hasDefault)\n    for _,case in ipairs(cases) do\n        assert(case[1]=='recv' or case[1]=='send','invalid select operation')\n        assert(case[2].kind=='Channel','expected channel')\n        assert(case[1]~='send' or case[3]~=nil,'cannot send nil')\n    end\n    -- Probe before registering so a select cannot rendezvous with itself.\n    for i,case in ipairs(cases) do\n        if case[1]=='recv' then\n            local ok,v=tryRecv(case[2])\n            if ok then return i,v end\n        elseif trySend(case[2],case[3]) then return i,nil end\n    end\n    if hasDefault then return 0,nil end\n    local w={task=current}\n    for i,case in ipairs(cases) do register(w,case[2][case[1]],i,case[3]) end\n    return park(w)\nend\nfunction R.close(c)\n    c.closed=true\n    while c.recv.first do wake(c.recv.first) end\n    while c.send.first do wake(c.send.first,nil,'closed channel') end\nend\n\nlocal ffi\nlocal function native()\n    if not ffi then\n        local ok,mod=pcall(require,'ffi')\n        assert(ok,'C interop requires LuaJIT ffi')\n        ffi=mod\n    end\n    return ffi\nend\nfunction R.cdef(decl) return native().cdef(decl) end\nfunction R.loadlib(name) return native().load(name) end\nfunction R.cstr(ptr) return native().string(ptr) end\n-- FFI returns 64-bit integers as cdata. Convert them to Simp numbers.\nfunction R.cvalue(v)\n    if type(v)~='cdata' then return v end\n    local s=tostring(v)\n    local digits=s:match('^(-?%d+)LL$') or s:match('^(-?%d+)ULL$')\n    if digits then return R.num(digits) end\n    return v\nend\n-- C takes machine numbers: convert arbitrary-precision values at the boundary.\nlocal function cplain(v)\n    if type(v)=='table' and R.numeric(v) then return tonumber(R.numberKey(v)) end\n    return v\nend\nfunction R.cargs(...)\n    local n=select('#',...)\n    local a={}\n    for i=1,n do a[i]=cplain((select(i,...))) end\n    return unpack(a,1,n)\nend\nR.C=setmetatable({}, {\n    __index=function(_,name) return function(...) return R.cvalue(native().C[name](R.cargs(...))) end end,\n    __call=function(_,name,...) return R.cvalue(native().C[name](R.cargs(...))) end\n})\nend\n\n-- Embedded after local R = {}. Magnitudes are unsigned decimal strings;\n-- scale counts fractional places. Keep native results short enough that\n-- LuaJIT's default tostring never rounds them or switches to exponent form.\ndo\n    local mt = {}\n    local function trim(s)\n        local i = s:find('[^0]')\n        return i and s:sub(i) or '0'\n    end\n\n    local function pad(s, n)\n        if s == '0' or n == 0 then return s end\n        return s .. string.rep('0', n)\n    end\n\n    local function make(sign, digits, scale)\n        digits = trim(digits)\n        if digits == '0' then return 0 end\n        if scale < 0 then\n            digits, scale = pad(digits, -scale), 0\n        elseif scale > 0 then\n            local last = #digits\n            while scale > 0 and digits:byte(last) == 48 do\n                last, scale = last - 1, scale - 1\n            end\n            digits = digits:sub(1, last)\n        end\n        if scale == 0 and #digits <= 14 then return sign * tonumber(digits) end\n        return setmetatable({sign = sign, digits = digits, scale = scale}, mt)\n    end\n\n    function R.num(s)\n        if type(s) ~= 'string' then error('expected numeric string') end\n        local body, exp = s:match('^([+-]?[%d.]+)[eE]([+-]?%d+)$')\n        local prefix, whole, frac = (body or s):match('^([+-]?)(%d*)%.?(%d*)$')\n        if not prefix or whole .. frac == '' then error('invalid number: ' .. s) end\n        exp = tonumber(exp or '0')\n        if exp < -1000000 or exp > 1000000 then error('decimal exponent out of range') end\n        return make(prefix == '-' and -1 or 1, whole .. frac, #frac - exp)\n    end\n\n    function R.numeric(v)\n        if type(v) == 'number' then return v > -math.huge and v < math.huge end\n        return type(v) == 'table' and getmetatable(v) == mt\n    end\n\n    local function parts(v)\n        if not R.numeric(v) then error('expected finite number') end\n        if type(v) == 'table' then return v.sign, v.digits, v.scale end\n        if v == 0 then return 1, '0', 0 end\n        if v % 1 ~= 0 then return parts(R.num(tostring(v))) end\n        local s = math.type and math.type(v) == 'integer' and tostring(v) or string.format('%.0f', v)\n        if v < 0 then return -1, s:sub(2), 0 end\n        return 1, s, 0\n    end\n\n    function R.numberKey(v)\n        local sign, d, k = parts(v)\n        if k >= #d then\n            d = '0.' .. string.rep('0', k - #d) .. d\n        elseif k > 0 then\n            d = d:sub(1, #d-k) .. '.' .. d:sub(#d-k+1)\n        end\n        return (sign < 0 and '-' or '') .. d\n    end\n\n    local function cmp(a, b)\n        if #a ~= #b then return #a < #b and -1 or 1 end\n        if a == b then return 0 end\n        return a < b and -1 or 1\n    end\n\n    local function align(a, i, b, j)\n        local k = math.max(i, j)\n        return pad(a, k-i), pad(b, k-j), k\n    end\n\n    function R.compare(x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if s ~= t then return s end\n        return s * cmp(align(a, i, b, j))\n    end\n\n    function R.neg(x)\n        local s, a, i = parts(x)\n        return make(-s, a, i)\n    end\n\n    -- Compute a + direction*b, with a >= b for subtraction.\n    local function combine(a, b, direction)\n        local out, carry = {}, 0\n        local n = math.max(#a, #b)\n        for p = 0, n-1 do\n            local x = p < #a and a:byte(#a-p)-48 or 0\n            local y = p < #b and b:byte(#b-p)-48 or 0\n            local z = x + direction*y + carry\n            out[n-p+1] = string.char(48 + z%10)\n            carry = math.floor(z/10)\n        end\n        out[1] = carry == 1 and '1' or ''\n        return trim(table.concat(out))\n    end\n\n    -- Base 10^6 keeps each multiply-accumulate below 2^53 on LuaJIT.\n    local function chunks(d)\n        local v = {}\n        for i = #d, 1, -6 do v[#v+1] = tonumber(d:sub(math.max(1, i-5), i)) end\n        return v\n    end\n\n    local function mul(a, b)\n        if a == '0' or b == '0' then return '0' end\n        local x, y, out = chunks(a), chunks(b), {}\n        for i = 1, #x do\n            local carry = 0\n            for j = 1, #y do\n                local p = i+j-1\n                local z = x[i]*y[j] + (out[p] or 0) + carry\n                out[p], carry = z%1000000, math.floor(z/1000000)\n            end\n            out[i+#y] = carry\n        end\n        local text = {}\n        for i = #out, 1, -1 do text[#text+1] = string.format('%06d', out[i]) end\n        return trim(table.concat(text))\n    end\n\n    local function divide(a, b, fractional)\n        if b == '0' then error('division by zero') end\n        local multiples = {[0] = '0', b}\n        for n = 2, 9 do multiples[n] = combine(multiples[n-1], b, 1) end\n        local rem, out = '0', {}\n        local function step(d)\n            rem = trim(rem .. d)\n            local n = 9\n            while cmp(rem, multiples[n]) < 0 do n = n-1 end\n            if n > 0 then rem = combine(rem, multiples[n], -1) end\n            out[#out+1] = string.char(48+n)\n        end\n        for p = 1, #a do step(a:sub(p,p)) end\n        local q = trim(table.concat(out))\n        if not fractional or rem == '0' then return q, rem, 0 end\n\n        -- A terminating reduced denominator divides 10^k for k <= log2(b).\n        -- Continue far enough to distinguish it from a repeating quotient.\n        local limit = math.max(4*#b, #b+34)\n        out = {}\n        while rem ~= '0' and #out < limit do step('0') end\n        local frac = table.concat(out)\n        if rem ~= '0' then\n            if #q > 34 then return pad(q:sub(1,34), #q-34), rem, 0 end\n            local places = q == '0' and frac:find('[^0]')+33 or 34-#q\n            frac = frac:sub(1, places)\n        end\n        return q .. frac, rem, #frac\n    end\n\n    local function power(x, sign, exponent, scale)\n        if scale ~= 0 then error('expected integer exponent') end\n        if exponent == '0' then return 1 end\n        if R.compare(x, 0) == 0 then\n            if sign < 0 then error('division by zero') end\n            return 0\n        end\n        if R.compare(x, 1) == 0 then return 1 end\n        if R.compare(x, -1) == 0 then return exponent:byte(-1)%2 == 0 and 1 or -1 end\n        local n = tonumber(exponent)\n        if n > 9007199254740991 then error('power exponent out of range') end\n        local result = 1\n        while n > 0 do\n            if n%2 == 1 then result = R.arith('*', result, x) end\n            n = math.floor(n/2)\n            if n > 0 then x = R.arith('*', x, x) end\n        end\n        if sign < 0 then return R.arith('/', 1, result) end\n        return result\n    end\n\n    function R.arith(op, x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if op == '*' then return make(s*t, mul(a,b), i+j) end\n        if op == '^' or op == '**' then return power(x, t, b, j) end\n        local k\n        a, b, k = align(a, i, b, j)\n        if op == '+' or op == '-' then\n            if op == '-' then t = -t end\n            if s == t then return make(s, combine(a,b,1), k) end\n            if cmp(a,b) < 0 then return make(t, combine(b,a,-1), k) end\n            return make(s, combine(a,b,-1), k)\n        end\n        if op == '/' or op == '//' or op == '%' then\n            local q, r, places = divide(a, b, op == '/')\n            if op == '/' then return make(s*t, q, places) end\n            if s ~= t and r ~= '0' then\n                q, r = combine(q,'1',1), combine(b,r,-1)\n            end\n            if op == '%' then return make(t, r, k) end\n            return make(s*t, q, 0)\n        end\n        error('unknown arithmetic operator: ' .. tostring(op))\n    end\n\n    function R.abs(x)\n        if R.compare(x,0) < 0 then return R.neg(x) end\n        return x\n    end\n    function R.min(x,y)\n        if R.compare(x,y) <= 0 then return x end\n        return y\n    end\n    function R.max(x,y)\n        if R.compare(x,y) >= 0 then return x end\n        return y\n    end\n    function R.clamp(x,lo,hi)\n        assert(R.compare(lo,hi) <= 0,'clamp bounds reversed')\n        if R.compare(x,lo) < 0 then return lo end\n        if R.compare(x,hi) > 0 then return hi end\n        return x\n    end\n    function R.floor(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s < 0 and -1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s < 0 and frac:find('[^0]') then return R.arith('-',v,1) end\n        return v\n    end\n    function R.ceil(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s > 0 and 1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s > 0 and frac:find('[^0]') then return R.arith('+',v,1) end\n        return v\n    end\n    function R.round(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        local whole = #a > k and a:sub(1,#a-k) or '0'\n        local frac = #a > k and a:sub(#a-k+1) or string.rep('0',k-#a)..a\n        local v = make(1,whole,0)\n        if frac:byte(1) >= 53 then v = R.arith('+',v,1) end\n        if s < 0 then return R.neg(v) end\n        return v\n    end\n    function R.gcd(a,b)\n        local _,_,ka = parts(a); local _,_,kb = parts(b)\n        assert(ka == 0 and kb == 0,'gcd expects integers')\n        local x,y = R.abs(a),R.abs(b)\n        while R.compare(y,0) ~= 0 do\n            local r = R.arith('%',x,y)\n            x,y = y,R.abs(r)\n        end\n        return x\n    end\n    function R.divmod(a,b)\n        return R.tuple(R.arith('//',a,b), R.arith('%',a,b))\n    end\n    function R.sqrt(x)\n        if R.compare(x,0) < 0 then error('sqrt of negative number') end\n        if R.compare(x,0) == 0 then return 0 end\n        local approx = tonumber(R.numberKey(x))\n        if not approx or approx == math.huge then error('number out of range for sqrt') end\n        local y = R.num(string.format('%.17g',math.sqrt(approx)))\n        for _=1,8 do y = R.arith('/',R.arith('+',y,R.arith('/',x,y)),2) end\n        return y\n    end\n    function R.pow(x,y) return R.arith('^',x,y) end\n    function R.parse_int(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?%d+$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.parse_decimal(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?[%d%.]+[eE]?[+-]?%d*$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.random() return math.random() end\n    function R.random_int(lo,hi)\n        local a,b = tonumber(R.numberKey(lo)),tonumber(R.numberKey(hi))\n        assert(a and b and a <= b,'invalid random range')\n        return math.random(a,b)\n    end\n    function R.random_seed(seed)\n        math.randomseed(tonumber(R.numberKey(seed)))\n        return R.None\n    end\n\n    mt.__tostring, mt.__unm = R.numberKey, R.neg\n    mt.__eq = function(a,b) return R.compare(a,b) == 0 end\n    mt.__lt = function(a,b) return R.compare(a,b) < 0 end\n    mt.__le = function(a,b) return R.compare(a,b) <= 0 end\n    for name, op in pairs({__add='+', __sub='-', __mul='*', __div='/', __idiv='//', __mod='%', __pow='^'}) do\n        mt[name] = function(a,b) return R.arith(op,a,b) end\n    end\nend\n\ndo\nlocal unpack = table.unpack or unpack\nlocal spread, kw, named = {}, {}, {}\nfunction R.spread(list) return setmetatable({list}, spread) end\nfunction R.kw(map) return setmetatable({map}, kw) end\nfunction R.named(name,value) return setmetatable({name,value}, named) end\n\nfunction R.args(...)\n    local a,k = R.list(), R.map('',{})\n    local function keyword(name,value)\n        assert(type(name)=='string', 'expected string keyword')\n        assert(R.get(k,name)==nil, 'duplicate keyword: '..name)\n        R.set(k,name,value)\n    end\n    for i=1,select('#',...) do\n        local v = select(i,...)\n        local marker = getmetatable(v)\n        if marker==spread then\n            assert(R.is(v[1],'List') or R.is(v[1],'Tuple'), 'expected list to spread')\n            for _,x in ipairs(v[1]) do a[#a+1]=x end\n        elseif marker==kw then\n            assert(type(v[1])=='table' and v[1].entries, 'expected keyword map')\n            for _,e in ipairs(v[1].order) do keyword(e.key,e.value) end\n        elseif marker==named then\n            keyword(v[1],v[2])\n        else\n            assert(v~=nil, 'use None instead of nil')\n            a[#a+1]=v\n        end\n    end\n    return a,k\nend\n\n-- Keep keywords marked so forwarding through a vararg wrapper is lossless.\nfunction R.call(fn,...)\n    for i=1,select('#',...) do\n        local marker = getmetatable((select(i,...)))\n        if marker==spread or marker==kw or marker==named then\n            local a,k = R.args(...)\n            if #k.order>0 then a[#a+1]=R.kw(k) end\n            return fn(unpack(a))\n        end\n    end\n    return fn(...)\nend\n\nlocal callable = {__call=function(self,...) return R.call(self.fn,...) end}\nlocal nameKey,docKey,wrappedKey = R.atom('name'),R.atom('doc'),R.atom('wrapped')\nfunction R.fn(name,fn,doc)\n    return setmetatable({kind='Fn',fn=R.catch(fn),[nameKey]=name,[docKey]=doc or R.None,[wrappedKey]=R.None}, callable)\nend\nR.FunTools = {__module=true}\nfunction R.FunTools.wraps(original)\n    return function(wrapper)\n        if type(wrapper)=='function' then wrapper=R.fn(original[nameKey],wrapper) end\n        wrapper[nameKey],wrapper[docKey],wrapper[wrappedKey] = original[nameKey],original[docKey],original\n        return wrapper\n    end\nend\nfunction R.field(v,name)\n    if v.__module then\n        assert(v[name]~=nil,'unknown field: '..name)\n        return v[name]\n    end\n    return R.get(v,R.atom(name))\nend\nfunction R.dot(receiver,name,fallback,...)\n    if receiver==R.C then return R.call(R.C[name],...) end\n    if type(receiver)=='table' and receiver.__module then\n        assert(name:sub(1,1)~='_', 'private module field: '..name)\n        local field = R.get(receiver,name)\n        assert(field~=nil, 'unknown module field: '..name)\n        return R.call(field,...)\n    end\n    if type(receiver)=='table' and (receiver.entries or receiver.kind=='Fn') then\n        local field=R.get(receiver,R.atom(name))\n        if field~=nil then return R.call(field,...) end\n    end\n    return R.call(fallback,receiver,...)\nend\n\nlocal function kind(v)\n    if R.numeric(v) then return 'Num' end\n    local t = type(v)\n    if t=='table' then return rawget(v,'kind') or t end\n    if t=='string' then return 'Str' end\n    if t=='boolean' then return 'Bool' end\n    if t=='function' then return 'Fn' end\n    return t\nend\n\n-- Split only outside nested generic arguments.\nlocal function split(s,sep)\n    local parts,start,depth = {},1,0\n    for i=1,#s do\n        local c=s:sub(i,i)\n        if c=='[' or c=='<' or c=='{' then depth=depth+1\n        elseif c==']' or c=='>' or c=='}' then depth=depth-1\n        elseif depth==0 and c==sep then\n            parts[#parts+1]=s:sub(start,i-1)\n            start=i+1\n        end\n    end\n    parts[#parts+1]=s:sub(start)\n    return parts\nend\nlocal function isChar(v)\n    return type(v)=='string' and v:match('^[%z\\1-\\127\\194-\\244][\\128-\\191]*$')~=nil\nend\nlocal function dynamicType(v)\n    local t=kind(v)\n    if t=='Num' then return R.numberKey(v):find('%.') and 'Decimal' or 'Int' end\n    if t=='Str' and isChar(v) then return 'Char' end\n    return t\nend\nlocal function matches(v,s,G)\n    local union=split(s,'|')\n    if #union>1 then\n        -- Only commit bindings from a successful alternative.\n        for _,alt in ipairs(union) do\n            local trial=setmetatable({}, {__index=G})\n            if matches(v,alt,trial) then\n                for name,t in pairs(trial) do G[name]=t end\n                return true\n            end\n        end\n        return false\n    end\n    local record,keys=s:match('^([%w_]+)%%{(.*)}$')\n    if record then\n        if kind(v)~=record or type(v)~='table' or not v.entries then return false end\n        local required,extras={},{}\n        for k in keys:gmatch('[^,]+') do\n            local prefix=k:sub(1,1)\n            if prefix==\"'\" then extras[#extras+1]=k\n            else\n                local key\n                if prefix=='@' then key=R.atom(k:sub(2))\n                else key=k:sub(2):gsub('..',function(pair) return string.char(tonumber(pair,16)) end) end\n                if R.get(v,key)==nil then return false end\n                required[key]=true\n            end\n        end\n        if #extras==0 then return true end\n        local function accepts(extra,t)\n            local g=G[extra]\n            if g==nil then return true end\n            if type(g)=='string' then return g==t end\n            if type(g)=='table' then return g[t]==true end\n            return false\n        end\n        local function repr(key)\n            if type(key)=='string' then return 's'..key end\n            if R.numeric(key) then return 'n'..R.numberKey(key) end\n            if type(key)=='table' and key.kind=='Atom' then return 'a'..key.name end\n            return type(key)..R.str(key)\n        end\n        local available={}\n        for _,e in ipairs(v.order) do\n            if not required[e.key] then\n                available[#available+1]={key=e.key,type=dynamicType(e.key)}\n            end\n        end\n        table.sort(available,function(a,b)\n            if a.type~=b.type then return a.type<b.type end\n            return repr(a.key)<repr(b.key)\n        end)\n        local assignment,used,results={},{},{}\n        local found=false\n        local function search(pos)\n            if pos>#extras then\n                found=true\n                for i,extra in ipairs(extras) do\n                    local set=results[extra]\n                    if not set then set={}; results[extra]=set end\n                    set[assignment[i]]=true\n                end\n                return\n            end\n            local extra=extras[pos]\n            for idx,cand in ipairs(available) do\n                if not used[idx] and accepts(extra,cand.type) then\n                    used[idx]=true\n                    assignment[pos]=cand.type\n                    search(pos+1)\n                    used[idx]=false\n                    assignment[pos]=nil\n                end\n            end\n        end\n        search(1)\n        if not found then return false end\n        for extra,set in pairs(results) do G[extra]=set end\n        return true\n    end\n    local base,args=s:match('^([%w_]+)%[(.*)%]$')\n    if not base then base,args=s:match('^([%w_]+)<(.*)>$') end\n    if not base then base,args=s:match(\"^([%w_]+)('[%w_]+)$\") end\n    base=base or s\n    if base=='Any' then return true end\n    if base:sub(1,1)==\"'\" then\n        local t=dynamicType(v)\n        if type(G[base])=='table' then\n            if not G[base][t] then return false end\n            G[base]=t\n            return true\n        end\n        if G[base] then return G[base]==t end\n        G[base]=t\n        return true\n    end\n    if base=='Option' then return v==R.None or (R.is(v,'Some',1) and (not args or matches(v[1],args,G))) end\n    if base=='Result' then return R.is(v,'Ok',1) or R.is(v,'Err',1) end\n    if base=='Decimal' then return R.numeric(v) end\n    if base=='Char' then return isChar(v) end\n    if base=='Number' then return R.numeric(v) end\n    if base=='Int' then return R.numeric(v) and not R.numberKey(v):find('%.') end\n    if kind(v)~=base then return false end\n    if not args then return true end\n    local types=split(args,',')\n    if base=='List' then\n        if #types~=1 then return false end\n        for _,x in ipairs(v) do if not matches(x,types[1],G) then return false end end\n    elseif base=='Map' then\n        if #types~=2 then return false end\n        for _,e in ipairs(v.order) do\n            if not matches(e.key,types[1],G) or not matches(e.value,types[2],G) then return false end\n        end\n    elseif base=='Tuple' then\n        if #types~=#v then return false end\n        for i,t in ipairs(types) do if not matches(v[i],t,G) then return false end end\n    end\n    return true\nend\nfunction R.typed(value,s,G,label)\n    assert(matches(value,(s:gsub('%s+','')),G or {}), 'expected '..(label or s)..', got '..kind(value))\n    return value\nend\nR.listAssign = R.assign\nfunction R.assign(old,new)\n    assert(kind(old)==kind(new), 'cannot assign '..kind(new)..' to '..kind(old))\n    return new\nend\n\nR.ops = {}\nlocal active = setmetatable({}, {__mode='k'})\nfunction R.bin(op,a,b)\n    local fn=R.ops[op]\n    if fn then\n        -- Re-entering the same operator from its overload uses the built-in.\n        local thread=coroutine.running() or R\n        local busy=active[thread] or {}\n        if not busy[op] then\n            active[thread],busy[op]=busy,true\n            local ok,result=pcall(R.call,fn,a,b)\n            busy[op]=nil\n            if not ok then error(result,0) end\n            return result\n        end\n    end\n    if op=='in' then return R.contains(b,a) end\n        if op=='is' then return rawequal(a,b) end\n        if op=='==' then return R.eq(a,b) end\n    if op=='!=' or op=='~=' then return not R.eq(a,b) end\n    local cmp\n    if R.numeric(a) and R.numeric(b) then\n        if op~='<' and op~='>' and op~='<=' and op~='>=' then return R.arith(op,a,b) end\n        cmp=R.compare(a,b)\n    elseif type(a)=='string' and type(b)=='string' then\n        if op=='+' or op=='..' then return a..b end\n        if op=='/' then\n            if a=='' then return b end\n            return (a:gsub('/+$',''))..'/'..(b:gsub('^/+',''))\n        end\n        cmp=a==b and 0 or (a<b and -1 or 1)\n    end\n    if cmp then\n        if op=='<' then return cmp<0 end\n        if op=='>' then return cmp>0 end\n        if op=='<=' then return cmp<=0 end\n        if op=='>=' then return cmp>=0 end\n    end\n    error('unsupported operator: '..kind(a)..' '..op..' '..kind(b))\nend\n\n-- ",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"?"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," raises an unwind marker that R.catch turns into an early return from\n-- the innermost R.fn call. This keeps ? usable inside short-circuit\n-- expressions, arguments, closures and if-expressions.\nlocal unwind = {}\nfunction R.propagate(v)\n    if R.is(v,'Err') or v==R.None then\n        error({[unwind]=true,value=v},0)\n    end\n    assert(R.is(v,'Ok',1) or R.is(v,'Some',1),'expected Result or Option')\n    return v[1]\nend\nfunction R.catch(fn)\n    return function(...)\n        local ok,value=pcall(fn,...)\n        if ok then return value end\n        if type(value)=='table' and value[unwind] then return value.value end\n        error(value,0)\n    end\nend\nend\n\n-- Higher-level pure Lua standard library used by the implicit Prelude.\ndo\nlocal task_join = R.join\nlocal function kind(v) return type(v)=='table' and v.kind or nil end\nlocal function is_some(v) return R.is(v,'Some',1) end\nlocal function is_ok(v) return R.is(v,'Ok',1) end\nlocal function is_err(v) return R.is(v,'Err',1) end\nlocal function present(v) return is_some(v) or is_ok(v) end\nlocal function message(v)\n    if type(v)=='string' then return v end\n    return R.str(v)\nend\nlocal function order(a,b)\n    if R.numeric(a) and R.numeric(b) then return R.compare(a,b) end\n    if a < b then return -1 end\n    if a > b then return 1 end\n    return 0\nend\nlocal function utf8chars(s)\n    local out = {}\n    local i,n = 1,#s\n    while i <= n do\n        local b = s:byte(i)\n        local width = 1\n        if b >= 240 then width = 4 elseif b >= 224 then width = 3 elseif b >= 192 then width = 2 end\n        if i + width - 1 > n then width = 1 end\n        out[#out+1] = s:sub(i,i+width-1)\n        i = i + width\n    end\n    return out\nend\n\n-- ---- strings ----\nfunction R.split(text, separator)\n    assert(type(text)=='string' and type(separator)=='string','split expects strings')\n    local out = R.list()\n    if separator == '' then\n        out = utf8chars(text)\n        return out\n    end\n    local pos = 1\n    while true do\n        local first,last = text:find(separator,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        pos = last + 1\n    end\n    return out\nend\nfunction R.join(items, separator)\n    if separator == nil then return task_join(items) end\n    assert(type(separator)=='string','join separator must be a string')\n    local parts = {}\n    local i = 0\n    for value in R.iter(items) do\n        i = i + 1\n        parts[i] = type(value)=='string' and value or R.str(value)\n    end\n    return table.concat(parts,separator)\nend\nfunction R.lower(text)\n    assert(type(text)=='string','lower expects a string')\n    return string.lower(text)\nend\nfunction R.upper(text)\n    assert(type(text)=='string','upper expects a string')\n    return string.upper(text)\nend\nfunction R.trim(text)\n    assert(type(text)=='string','trim expects a string')\n    return (text:gsub('^%s+',''):gsub('%s+$',''))\nend\nfunction R.trim_start(text)\n    assert(type(text)=='string','trim_start expects a string')\n    return (text:gsub('^%s+',''))\nend\nfunction R.trim_end(text)\n    assert(type(text)=='string','trim_end expects a string')\n    return (text:gsub('%s+$',''))\nend\nfunction R.starts_with(text,prefix)\n    assert(type(text)=='string' and type(prefix)=='string','starts_with expects strings')\n    return text:sub(1,#prefix) == prefix\nend\nfunction R.ends_with(text,suffix)\n    assert(type(text)=='string' and type(suffix)=='string','ends_with expects strings')\n    return suffix == '' or text:sub(#text-#suffix+1) == suffix\nend\nfunction R.replace(text,old,new)\n    assert(type(text)=='string' and type(old)=='string' and type(new)=='string','replace expects strings')\n    if old == '' then return text end\n    local out,pos = {},1\n    while true do\n        local first,last = text:find(old,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        out[#out+1] = new\n        pos = last + 1\n    end\n    return table.concat(out)\nend\nfunction R.utf8_len(text)\n    assert(type(text)=='string','utf8_len expects a string')\n    return #utf8chars(text)\nend\nfunction R.utf8_chars(text)\n    assert(type(text)=='string','utf8_chars expects a string')\n    local out = R.list()\n    for _,ch in ipairs(utf8chars(text)) do out[#out+1] = ch end\n    return out\nend\nfunction R.utf8_slice(text,first,last)\n    assert(type(text)=='string','utf8_slice expects a string')\n    local chars = utf8chars(text)\n    local i = first and tonumber(R.numberKey(first)) or 0\n    local j = last and tonumber(R.numberKey(last)) or #chars\n    assert(i >= 0 and j >= i and j <= #chars,'utf8_slice out of bounds')\n    local out = {}\n    for p=i+1,j do out[#out+1] = chars[p] end\n    return table.concat(out)\nend\n\n-- ---- Option and Result ----\nfunction R.is_some(v) return is_some(v) end\nfunction R.is_none(v) return v == R.None end\nfunction R.is_ok(v) return is_ok(v) end\nfunction R.is_err(v) return is_err(v) end\nfunction R.ok(v)\n    if is_ok(v) then return R.Some(v[1]) end\n    if is_err(v) then return R.None end\n    if v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.err(v)\n    if is_err(v) then return R.Some(v[1]) end\n    if is_ok(v) then return R.None end\n    error('expected Result')\nend\nfunction R.unwrap(v)\n    if present(v) then return v[1] end\n    if v == R.None then error('called unwrap on None') end\n    if is_err(v) then error('called unwrap on Err: '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.unwrap_err(v)\n    if is_err(v) then return v[1] end\n    if is_ok(v) then error('called unwrap_err on Ok: '..R.str(v[1])) end\n    error('expected Result')\nend\nfunction R.expect(v,text)\n    if present(v) then return v[1] end\n    local msg = message(text)\n    if v == R.None then error(msg..': None') end\n    if is_err(v) then error(msg..': '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.expect_err(v,text)\n    if is_err(v) then return v[1] end\n    local msg = message(text)\n    if is_ok(v) then error(msg..': Ok('..R.str(v[1])..')') end\n    error('expected Result')\nend\nfunction R.unwrap_or(v,fallback)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.unwrap_or_else(v,fn)\n    if present(v) then return v[1] end\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.map_err(v,fn)\n    if is_err(v) then return R.Err(fn(v[1])) end\n    if is_ok(v) or v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.and_then(v,fn)\n    if v == R.None or is_err(v) then return v end\n    if present(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.or_else(v,fn)\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    if present(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.option_or(v,fallback)\n    if present(v) then return v end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.ok_or(v,err)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(err) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.ok_or_else(v,fn)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(fn()) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.is_some_and(v,predicate)\n    if not is_some(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.is_ok_and(v,predicate)\n    if not is_ok(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.inspect(v,fn)\n    if present(v) then fn(v[1]) end\n    return v\nend\nfunction R.map_or(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.map_or_else(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None then return fallback() end\n    if is_err(v) then return fallback(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.flatten(v)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return v end\n    error('expected Option or Result')\nend\n\n-- ---- collections ----\nfunction R.flat_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        for nested in R.iter(fn(value)) do out[#out+1] = nested end\n    end\n    return out\nend\nfunction R.filter_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        local mapped = fn(value)\n        if is_some(mapped) then out[#out+1] = mapped[1] end\n    end\n    return out\nend\nfunction R.partition(items,predicate)\n    local yes,no = R.list(),R.list()\n    for value in R.iter(items) do\n        if predicate(value) then yes[#yes+1] = value else no[#no+1] = value end\n    end\n    return R.tuple(yes,no)\nend\nfunction R.group_by(items,keyfn)\n    local out = R.map('',{})\n    for value in R.iter(items) do\n        local key = keyfn(value)\n        local bucket = R.get(out,key)\n        if bucket == nil then bucket = R.list(); R.set(out,key,bucket) end\n        bucket[#bucket+1] = value\n    end\n    return out\nend\nfunction R.unique(items)\n    local out = R.list()\n    for value in R.iter(items) do\n        local exists = false\n        for _,seen in ipairs(out) do if R.eq(seen,value) then exists = true; break end end\n        if not exists then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.take(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'take count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then break end\n        out[#out+1] = value; i = i + 1\n    end\n    return out\nend\nfunction R.skip(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'skip count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then out[#out+1] = value end\n        i = i + 1\n    end\n    return out\nend\nfunction R.take_while(items,predicate)\n    local out = R.list()\n    for value in R.iter(items) do\n        if not predicate(value) then break end\n        out[#out+1] = value\n    end\n    return out\nend\nfunction R.skip_while(items,predicate)\n    local out, keeping = R.list(),false\n    for value in R.iter(items) do\n        if not keeping and not predicate(value) then keeping = true end\n        if keeping then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.min_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) < 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.max_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) > 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.sort_by(items,keyfn)\n    local out = R.collect(items)\n    local keyed = {}\n    for i,value in ipairs(out) do keyed[i] = {value=value, key=keyfn(value), index=i} end\n    table.sort(keyed,function(a,b)\n        local c = order(a.key,b.key)\n        if c ~= 0 then return c < 0 end\n        return a.index < b.index\n    end)\n    for i,item in ipairs(keyed) do out[i] = item.value end\n    return out\nend\nfunction R.index_of(items,value) return R.find(items,value) end\nfunction R.sum_by(items,fn)\n    local sum = 0\n    for value in R.iter(items) do sum = R.arith('+',sum,fn(value)) end\n    return sum\nend\n\n-- ---- maps ----\nfunction R.entries(m)\n    assert(type(m)=='table' and m.entries,'entries expects a Map')\n    local out = R.list()\n    for tuple in R.iter(m) do out[#out+1] = tuple end\n    return out\nend\nfunction R.has_key(m,key)\n    assert(type(m)=='table' and m.entries,'has_key expects a Map')\n    return R.get(m,key) ~= nil\nend\nfunction R.get_or(m,key,fallback)\n    local value = R.get(m,key)\n    if value == nil then return fallback end\n    return value\nend\nfunction R.merge(a,b)\n    assert(type(a)=='table' and a.entries and type(b)=='table' and b.entries,'merge expects Maps')\n    local name = a.kind == 'Map' and '' or a.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(a.order) do R.set(out,e.key,e.value) end\n    for _,e in ipairs(b.order) do R.set(out,e.key,e.value) end\n    return out\nend\nfunction R.map_values(m,fn)\n    assert(type(m)=='table' and m.entries,'map_values expects a Map')\n    local name = m.kind == 'Map' and '' or m.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(m.order) do R.set(out,e.key,fn(e.value)) end\n    return out\nend\nfunction R.put(m,key,value)\n    assert(type(m)=='table' and m.entries,'put expects a Map')\n    R.set(m,key,value)\n    return m\nend\nfunction R.update(m,key,fn)\n    assert(type(m)=='table' and m.entries,'update expects a Map')\n    local current = R.get(m,key)\n    if current == nil then return m end\n    R.set(m,key,fn(current))\n    return m\nend\n\n-- ---- files, environment and paths ----\nlocal function io_available() return type(io)=='table' and io.open ~= nil end\nfunction R.cli_args()\n    local out = R.list()\n    if type(arg) ~= 'table' then return out end\n    local n = 0\n    for k in pairs(arg) do if type(k)=='number' and k > n then n = k end end\n    for i=1,n do out[#out+1] = tostring(arg[i]) end\n    return out\nend\nfunction R.env(name)\n    assert(type(name)=='string','env expects a variable name')\n    local ok,value = pcall(function() return os.getenv(name) end)\n    if not ok or value == nil then return R.None end\n    return R.Some(value)\nend\nfunction R.read_file(path)\n    assert(type(path)=='string','read_file expects a path')\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'rb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local data = f:read('*a')\n    f:close()\n    if data == nil then return R.Err('cannot read file') end\n    return R.Ok(data)\nend\nfunction R.write_file(path,data)\n    assert(type(path)=='string','write_file expects a path')\n    if type(data) ~= 'string' then data = R.str(data) end\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'wb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local ok,writeErr = f:write(data)\n    f:close()\n    if not ok then return R.Err(writeErr or 'cannot write file') end\n    return R.Ok(true)\nend\nfunction R.read_stdin()\n    if type(io) ~= 'table' or io.read == nil then return R.Err('io library unavailable') end\n    local data = io.read('*a')\n    if data == nil then return R.Err('cannot read stdin') end\n    return R.Ok(data)\nend\nfunction R.exit(code)\n    local n = code and tonumber(R.numberKey(code)) or 0\n    if os and os.exit then os.exit(n) end\n    return R.None\nend\nfunction R.path_join(a,b)\n    assert(type(a)=='string' and type(b)=='string','path_join expects strings')\n    if b:sub(1,1) == '/' or a == '' then return b end\n    if b == '' then return a end\n    if a:sub(-1) == '/' then return a..b end\n    return a..'/'..b\nend\nfunction R.path_dirname(path)\n    assert(type(path)=='string','path_dirname expects a string')\n    local trimmed = path:gsub('/+$','')\n    local i = trimmed:match('^.*()/')\n    if not i then return '.' end\n    if i == 1 then return '/' end\n    return trimmed:sub(1,i-1)\nend\nfunction R.path_basename(path)\n    assert(type(path)=='string','path_basename expects a string')\n    local trimmed = path:gsub('/+$','')\n    return trimmed:match('([^/]*)$') or ''\nend\nfunction R.path_ext(path)\n    assert(type(path)=='string','path_ext expects a string')\n    local base = path:match('([^/]*)$') or ''\n    local dot = base:match('()%.')\n    while dot do\n        local nextDot = base:match('()%.',dot+1)\n        if not nextDot then break end\n        dot = nextDot\n    end\n    if not dot or dot == 1 then return '' end\n    return base:sub(dot)\nend\nend\n\n\ndo\nlocal unpack = table.unpack or unpack\nlocal function wrap(lib,name)\n    return function(...)\n        local fn=assert(lib and lib[name], 'Lua library function unavailable: '..name)\n        local args = {...}\n        for i=1,#args do\n            local v=args[i]\n            if type(v)=='table' and R.numeric(v) then\n                args[i]=tonumber(R.numberKey(v))\n            end\n        end\n        local result = fn(unpack(args))\n        if result == nil then return R.None end\n        return result\n    end\nend\nR.Lua = {__module=true}\nR.Lua.string={__module=true}\nR.Lua.string.len=wrap(string,\"len\")\nR.Lua.string.lower=wrap(string,\"lower\")\nR.Lua.string.upper=wrap(string,\"upper\")\nR.Lua.string.reverse=wrap(string,\"reverse\")\nR.Lua.string.sub=wrap(string,\"sub\")\nR.Lua.string.rep=wrap(string,\"rep\")\nR.Lua.string.char=wrap(string,\"char\")\nR.Lua.string.format=wrap(string,\"format\")\nR.Lua.string.find=wrap(string,\"find\")\nR.Lua.string.match=wrap(string,\"match\")\nR.Lua.string.gmatch=wrap(string,\"gmatch\")\nR.Lua.string.gsub=wrap(string,\"gsub\")\nR.Lua.string.byte=wrap(string,\"byte\")\nR.Lua.math={__module=true}\nR.Lua.math.abs=wrap(math,\"abs\")\nR.Lua.math.ceil=wrap(math,\"ceil\")\nR.Lua.math.floor=wrap(math,\"floor\")\nR.Lua.math.sqrt=wrap(math,\"sqrt\")\nR.Lua.math.exp=wrap(math,\"exp\")\nR.Lua.math.log=wrap(math,\"log\")\nR.Lua.math.sin=wrap(math,\"sin\")\nR.Lua.math.cos=wrap(math,\"cos\")\nR.Lua.math.tan=wrap(math,\"tan\")\nR.Lua.math.rad=wrap(math,\"rad\")\nR.Lua.math.deg=wrap(math,\"deg\")\nR.Lua.math.min=wrap(math,\"min\")\nR.Lua.math.max=wrap(math,\"max\")\nR.Lua.math.fmod=wrap(math,\"fmod\")\nR.Lua.math.modf=function(x) local a,c=math.modf(tonumber(R.numberKey(x)) or x); return R.tuple(a,c) end\nR.Lua.math.random=wrap(math,\"random\")\nR.Lua.math.randomseed=wrap(math,\"randomseed\")\nR.Lua.table={__module=true}\nR.Lua.table.concat=wrap(table,\"concat\")\nR.Lua.table.insert=wrap(table,\"insert\")\nR.Lua.table.remove=wrap(table,\"remove\")\nR.Lua.table.sort=wrap(table,\"sort\")\nR.Lua.table.pack=wrap(table,\"pack\")\nR.Lua.os={__module=true}\nR.Lua.os.clock=wrap(os,\"clock\")\nR.Lua.os.time=wrap(os,\"time\")\nR.Lua.os.date=wrap(os,\"date\")\nend\n\n\ndo\n-- R.typed asserts on mismatch and can return false on success.\nfunction R.patternTyped(v,t,G)\n    local ok = pcall(R.typed,v,t,G)\n    return ok\nend\nfunction R.patternShape(v,tag)\n    return not v.entries and (v.tag==true)==tag\nend\nfunction R.patternMap(v,name)\n    return type(v)=='table' and v.entries~=nil and (name=='' or R.is(v,name))\nend\nfunction R.patternList(v,n)\n    return R.is(v,'List') and R.len(v)>=n\nend\nfunction R.patternPrefix(v,p)\n    return type(v)=='string' and v:sub(1,#p)==p\nend\nfunction R.patternAfter(v,p)\n    return v:sub(#p+1)\nend\nfunction R.patternArgs(a,k,names,rest,kw)\n    if not rest and #a>#names then return false end\n    local used={}\n    local count=0\n    for i,name in ipairs(names) do\n        if i<=#a then\n            if name and R.get(k,name)~=nil then return false end\n        else\n            if not name or used[name] or R.get(k,name)==nil then return false end\n            used[name]=true\n            count=count+1\n        end\n    end\n    return kw or count==R.len(k)\nend\nfunction R.patternArg(a,k,i,name)\n    if i<#a then return R.get(a,i) end\n    return R.get(k,name)\nend\nfunction R.patternRest(a,n)\n    local t=R.list()\n    for i=n+1,#a do t[#t+1]=a[i] end\n    return t\nend\nfunction R.patternKeys(k,names)\n    local used,t={},R.map('',{})\n    for _,name in ipairs(names) do if name then used[name]=true end end\n    for _,e in ipairs(k.order) do\n        if not used[e.key] then R.set(t,e.key,e.value) end\n    end\n    return t\nend\nend\n\nlocal P = {}\nP[\"filter\"] = R.fn(\"filter\",assert(R[\"filter\"]),\"Keep the elements for which predicate returns true. Returns a new list in encounter order and leaves the input unchanged.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2, 3].filter(|n|{n > 1})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 3]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"map\"] = R.fn(\"map\",assert(R[\"transform\"]),\"Apply transform to each element and return the results in a new list.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2].map(|n|{n * 2})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 4]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"transform\"] = R.fn(\"transform\",assert(R[\"transform\"]),\"Apply a function to each element and collect the results in order.\")\nP[\"size\"] = R.fn(\"size\",assert(R[\"size\"]),\"Count the elements in a collection, entries in a map, or bytes in a string.\")\nP[\"len\"] = R.fn(\"len\",assert(R[\"len\"]),\"Return the number of elements, map entries, or string bytes.\")\nP[\"empty\"] = R.fn(\"empty\",assert(R[\"empty\"]),\"Return true if the collection has no elements.\")\nP[\"all\"] = R.fn(\"all\",assert(R[\"all\"]),\"Return true if every element satisfies predicate. An empty input returns true.\")\nP[\"any\"] = R.fn(\"any\",assert(R[\"any\"]),\"Return true as soon as an element satisfies predicate. An empty input returns false.\")\nP[\"for_each\"] = R.fn(\"for_each\",assert(R[\"for_each\"]),\"Call action once for each element in iteration order.\")\nP[\"sum\"] = R.fn(\"sum\",assert(R[\"sum\"]),\"Add all elements, starting from zero.\")\nP[\"reduce\"] = R.fn(\"reduce\",assert(R[\"reduce\"]),\"Combine elements from left to right. Without an initial value the first element becomes the accumulator.\")\nP[\"fold\"] = R.fn(\"fold\",assert(R[\"fold\"]),\"Start with initial and call combine(accumulator, element) for each element.\")\nP[\"collect\"] = R.fn(\"collect\",assert(R[\"collect\"]),\"Copy an iterable into a new list, consuming an iterator if supplied.\")\nP[\"enumerate\"] = R.fn(\"enumerate\",assert(R[\"enumerate\"]),\"Yield (index, element) pairs. The first index defaults to zero.\")\nP[\"range\"] = R.fn(\"range\",assert(R[\"range\"]),\"Yield numbers up to but excluding stop. Start defaults to zero and step to one. The step must be nonzero.\")\nP[\"zip\"] = R.fn(\"zip\",assert(R[\"zip\"]),\"Pair corresponding elements in order, stopping at the shorter input.\")\nP[\"keys\"] = R.fn(\"keys\",assert(R[\"keys\"]),\"Return the keys in insertion order.\")\nP[\"values\"] = R.fn(\"values\",assert(R[\"values\"]),\"Return the values in key insertion order.\")\nP[\"at\"] = R.fn(\"at\",assert(R[\"at\"]),\"Return the element at a zero-based index. An invalid index raises an error.\")\nP[\"front\"] = R.fn(\"front\",assert(R[\"front\"]),\"Return the first element. An empty list raises an error.\")\nP[\"back\"] = R.fn(\"back\",assert(R[\"back\"]),\"Return the last element. An empty list raises an error.\")\nP[\"capacity\"] = R.fn(\"capacity\",assert(R[\"capacity\"]),\"Return the logical capacity, which is at least the current size.\")\nP[\"reserve\"] = R.fn(\"reserve\",assert(R[\"reserve\"]),\"Raise the logical capacity to at least count without changing the size.\")\nP[\"shrink_to_fit\"] = R.fn(\"shrink_to_fit\",assert(R[\"shrink_to_fit\"]),\"Set the logical capacity to the current size and return the same list.\")\nP[\"insert\"] = R.fn(\"insert\",assert(R[\"insert\"]),\"Insert value before the zero-based index and return the modified list.\")\nP[\"push_back\"] = R.fn(\"push_back\",assert(R[\"push_back\"]),\"Append value in place and return the same list.\")\nP[\"push_front\"] = R.fn(\"push_front\",assert(R[\"push_front\"]),\"Insert value at the beginning and return the modified list.\")\nP[\"push\"] = R.fn(\"push\",assert(R[\"push_back\"]),\"Append value in place. Alias for push_back.\")\nP[\"append\"] = R.fn(\"append\",assert(R[\"push_back\"]),\"Append one value and return the modified list.\")\nP[\"emplace_back\"] = R.fn(\"emplace_back\",assert(R[\"push_back\"]),\"Append one value in place. Alias for push_back.\")\nP[\"remove\"] = R.fn(\"remove\",assert(R[\"remove\"]),\"Remove and return the element at a zero-based index.\")\nP[\"pop_back\"] = R.fn(\"pop_back\",assert(R[\"pop_back\"]),\"Remove and return the last element. An empty list raises an error.\")\nP[\"pop_front\"] = R.fn(\"pop_front\",assert(R[\"pop_front\"]),\"Remove and return the first element. An empty list raises an error.\")\nP[\"pop\"] = R.fn(\"pop\",assert(R[\"pop_back\"]),\"Remove and return the last element. Alias for pop_back.\")\nP[\"erase\"] = R.fn(\"erase\",assert(R[\"erase\"]),\"Remove a key or index, or erase the half-open interval [start, stop) in place.\")\nP[\"clear\"] = R.fn(\"clear\",assert(R[\"clear\"]),\"Remove all elements or entries and return the same collection.\")\nP[\"resize\"] = R.fn(\"resize\",assert(R[\"resize\"]),\"Change the list size in place. New positions hold fill, defaulting to None.\")\nP[\"extend\"] = R.fn(\"extend\",assert(R[\"extend\"]),\"Append every element of other and return the modified list.\")\nP[\"assign\"] = R.fn(\"assign\",assert(R[\"listAssign\"]),\"Replace the contents with elements from another iterable or count copies of value.\")\nP[\"slice\"] = R.fn(\"slice\",assert(R[\"slice\"]),\"Copy elements from start inclusive to stop exclusive. Omitted bounds default to zero and the list size.\")\nP[\"swap\"] = R.fn(\"swap\",assert(R[\"swap\"]),\"Exchange the contents of two lists or swap two indexed elements in place.\")\nP[\"reverse\"] = R.fn(\"reverse\",assert(R[\"reverse\"]),\"Reverse the list in place and return it.\")\nP[\"sort\"] = R.fn(\"sort\",assert(R[\"sort\"]),\"Sort the list in place. An optional comparator returns true when its first argument belongs before its second.\")\nP[\"sorted\"] = R.fn(\"sorted\",assert(R[\"sorted\"]),\"Return a sorted copy without changing the input. The optional comparator must not block.\")\nP[\"find_if\"] = R.fn(\"find_if\",assert(R[\"find_if\"]),\"Return the zero-based index of the first matching element, or -1 if none matches.\")\nP[\"find\"] = R.fn(\"find\",assert(R[\"find\"]),\"Return the first zero-based index of value, or -1 if absent.\")\nP[\"contains\"] = R.fn(\"contains\",assert(R[\"contains\"]),\"Test whether the collection contains value. For maps this tests key membership.\")\nP[\"count\"] = R.fn(\"count\",assert(R[\"count\"]),\"Count the elements equal to value.\")\nP[\"split\"] = R.fn(\"split\",assert(R[\"split\"]),\"Split text by a literal separator. An empty separator splits into UTF-8 characters.\")\nP[\"join\"] = R.fn(\"join\",assert(R[\"join\"]),\"Join values with a separator. With one task argument, wait for the spawned task.\")\nP[\"lower\"] = R.fn(\"lower\",assert(R[\"lower\"]),\"Convert ASCII letters to lowercase.\")\nP[\"upper\"] = R.fn(\"upper\",assert(R[\"upper\"]),\"Convert ASCII letters to uppercase.\")\nP[\"trim\"] = R.fn(\"trim\",assert(R[\"trim\"]),\"Remove leading and trailing whitespace.\")\nP[\"trim_start\"] = R.fn(\"trim_start\",assert(R[\"trim_start\"]),\"Remove leading whitespace.\")\nP[\"trim_end\"] = R.fn(\"trim_end\",assert(R[\"trim_end\"]),\"Remove trailing whitespace.\")\nP[\"starts_with\"] = R.fn(\"starts_with\",assert(R[\"starts_with\"]),\"Return true when text starts with prefix.\")\nP[\"ends_with\"] = R.fn(\"ends_with\",assert(R[\"ends_with\"]),\"Return true when text ends with suffix.\")\nP[\"replace\"] = R.fn(\"replace\",assert(R[\"replace\"]),\"Replace every plain occurrence of old with new.\")\nP[\"utf8_len\"] = R.fn(\"utf8_len\",assert(R[\"utf8_len\"]),\"Count Unicode code points in text.\")\nP[\"utf8_chars\"] = R.fn(\"utf8_chars\",assert(R[\"utf8_chars\"]),\"Split text into single UTF-8 characters.\")\nP[\"utf8_slice\"] = R.fn(\"utf8_slice\",assert(R[\"utf8_slice\"]),\"Extract a zero-based half-open slice by Unicode code points.\")\nP[\"is_some\"] = R.fn(\"is_some\",assert(R[\"is_some\"]),\"Return true when value is Some.\")\nP[\"is_none\"] = R.fn(\"is_none\",assert(R[\"is_none\"]),\"Return true when value is None.\")\nP[\"is_ok\"] = R.fn(\"is_ok\",assert(R[\"is_ok\"]),\"Return true when value is Ok.\")\nP[\"is_err\"] = R.fn(\"is_err\",assert(R[\"is_err\"]),\"Return true when value is Err.\")\nP[\"ok\"] = R.fn(\"ok\",assert(R[\"ok\"]),\"Convert a Result to Option: Ok(x) becomes Some(x), Err becomes None.\")\nP[\"err\"] = R.fn(\"err\",assert(R[\"err\"]),\"Convert a Result to Option: Err(e) becomes Some(e), Ok becomes None.\")\nP[\"unwrap\"] = R.fn(\"unwrap\",assert(R[\"unwrap\"]),\"Unwrap Ok or Some, raising an error for Err or None.\")\nP[\"unwrap_err\"] = R.fn(\"unwrap_err\",assert(R[\"unwrap_err\"]),\"Unwrap the error of Err, raising an error for Ok.\")\nP[\"expect\"] = R.fn(\"expect\",assert(R[\"expect\"]),\"Unwrap Ok or Some, raising message with the failing value otherwise.\")\nP[\"expect_err\"] = R.fn(\"expect_err\",assert(R[\"expect_err\"]),\"Unwrap Err, raising message with Ok otherwise.\")\nP[\"unwrap_or\"] = R.fn(\"unwrap_or\",assert(R[\"unwrap_or\"]),\"Return the contained value, or fallback for Err and None.\")\nP[\"unwrap_or_else\"] = R.fn(\"unwrap_or_else\",assert(R[\"unwrap_or_else\"]),\"Return the contained value, or call fallback lazily for Err or None.\")\nP[\"map_err\"] = R.fn(\"map_err\",assert(R[\"map_err\"]),\"Transform an Err value, leaving Ok and Option values unchanged.\")\nP[\"and_then\"] = R.fn(\"and_then\",assert(R[\"and_then\"]),\"Chain Option or Result computations without nested matching.\")\nP[\"or_else\"] = R.fn(\"or_else\",assert(R[\"or_else\"]),\"Return the value when present, otherwise call a fallback producing a value.\")\nP[\"or\"] = R.fn(\"or\",assert(R[\"option_or\"]),\"Return the value when present, otherwise return the fallback value.\")\nP[\"ok_or\"] = R.fn(\"ok_or\",assert(R[\"ok_or\"]),\"Convert None to Err(err) and Some(x) to Ok(x).\")\nP[\"ok_or_else\"] = R.fn(\"ok_or_else\",assert(R[\"ok_or_else\"]),\"Convert None to Err(fallback()) and Some(x) to Ok(x).\")\nP[\"is_some_and\"] = R.fn(\"is_some_and\",assert(R[\"is_some_and\"]),\"Return true when Some exists and satisfies predicate.\")\nP[\"is_ok_and\"] = R.fn(\"is_ok_and\",assert(R[\"is_ok_and\"]),\"Return true when Ok exists and satisfies predicate.\")\nP[\"inspect\"] = R.fn(\"inspect\",assert(R[\"inspect\"]),\"Call action on the contained value when present and return the original value.\")\nP[\"map_or\"] = R.fn(\"map_or\",assert(R[\"map_or\"]),\"Map or return a default value when Err or None.\")\nP[\"map_or_else\"] = R.fn(\"map_or_else\",assert(R[\"map_or_else\"]),\"Map or call a lazy default function when Err or None.\")\nP[\"flatten\"] = R.fn(\"flatten\",assert(R[\"flatten\"]),\"Flatten a nested Option or Result by one level.\")\nP[\"flat_map\"] = R.fn(\"flat_map\",assert(R[\"flat_map\"]),\"Map each element to an iterable and concatenate the results.\")\nP[\"filter_map\"] = R.fn(\"filter_map\",assert(R[\"filter_map\"]),\"Map elements and keep only Some results.\")\nP[\"partition\"] = R.fn(\"partition\",assert(R[\"partition\"]),\"Split elements into a tuple of passing and failing lists.\")\nP[\"group_by\"] = R.fn(\"group_by\",assert(R[\"group_by\"]),\"Group elements into a Map keyed by the result of key.\")\nP[\"unique\"] = R.fn(\"unique\",assert(R[\"unique\"]),\"Remove duplicate elements while preserving first occurrence order.\")\nP[\"take\"] = R.fn(\"take\",assert(R[\"take\"]),\"Return at most count elements from the front.\")\nP[\"skip\"] = R.fn(\"skip\",assert(R[\"skip\"]),\"Return elements after skipping the first count.\")\nP[\"take_while\"] = R.fn(\"take_while\",assert(R[\"take_while\"]),\"Take elements while predicate is true.\")\nP[\"skip_while\"] = R.fn(\"skip_while\",assert(R[\"skip_while\"]),\"Skip elements while predicate is true, then keep the rest.\")\nP[\"min_by\"] = R.fn(\"min_by\",assert(R[\"min_by\"]),\"Return Some(element) with the smallest key, or None when empty.\")\nP[\"max_by\"] = R.fn(\"max_by\",assert(R[\"max_by\"]),\"Return Some(element) with the largest key, or None when empty.\")\nP[\"sort_by\"] = R.fn(\"sort_by\",assert(R[\"sort_by\"]),\"Return a copy sorted by the key returned from keyfn.\")\nP[\"index_of\"] = R.fn(\"index_of\",assert(R[\"index_of\"]),\"Return the zero-based index of value, or -1 when absent.\")\nP[\"sum_by\"] = R.fn(\"sum_by\",assert(R[\"sum_by\"]),\"Sum values produced by fn for every element.\")\nP[\"entries\"] = R.fn(\"entries\",assert(R[\"entries\"]),\"Return key-value pairs in insertion order.\")\nP[\"has_key\"] = R.fn(\"has_key\",assert(R[\"has_key\"]),\"Return true when key exists in the map.\")\nP[\"get_or\"] = R.fn(\"get_or\",assert(R[\"get_or\"]),\"Return the value for key, or fallback when the key is absent.\")\nP[\"merge\"] = R.fn(\"merge\",assert(R[\"merge\"]),\"Return a new map containing entries of left and right; right wins on duplicates.\")\nP[\"map_values\"] = R.fn(\"map_values\",assert(R[\"map_values\"]),\"Return a new map with transform applied to each entry value.\")\nP[\"put\"] = R.fn(\"put\",assert(R[\"put\"]),\"Set a key in place and return the map.\")\nP[\"update\"] = R.fn(\"update\",assert(R[\"update\"]),\"Replace an existing value with transform(value) and return the map.\")\nP[\"abs\"] = R.fn(\"abs\",assert(R[\"abs\"]),\"Return the absolute value.\")\nP[\"min\"] = R.fn(\"min\",assert(R[\"min\"]),\"Return the smaller of two numbers.\")\nP[\"max\"] = R.fn(\"max\",assert(R[\"max\"]),\"Return the larger of two numbers.\")\nP[\"clamp\"] = R.fn(\"clamp\",assert(R[\"clamp\"]),\"Clamp x into the inclusive range [low, high].\")\nP[\"floor\"] = R.fn(\"floor\",assert(R[\"floor\"]),\"Round down to an integer.\")\nP[\"ceil\"] = R.fn(\"ceil\",assert(R[\"ceil\"]),\"Round up to an integer.\")\nP[\"round\"] = R.fn(\"round\",assert(R[\"round\"]),\"Round to the nearest integer, halves away from zero.\")\nP[\"gcd\"] = R.fn(\"gcd\",assert(R[\"gcd\"]),\"Return the greatest common divisor of two integers.\")\nP[\"divmod\"] = R.fn(\"divmod\",assert(R[\"divmod\"]),\"Return the integer quotient and remainder as a tuple.\")\nP[\"parse_int\"] = R.fn(\"parse_int\",assert(R[\"parse_int\"]),\"Parse a decimal integer, returning None when invalid.\")\nP[\"parse_decimal\"] = R.fn(\"parse_decimal\",assert(R[\"parse_decimal\"]),\"Parse a decimal number, returning None when invalid.\")\nP[\"sqrt\"] = R.fn(\"sqrt\",assert(R[\"sqrt\"]),\"Return the square root with high-precision decimal iteration.\")\nP[\"pow\"] = R.fn(\"pow\",assert(R[\"pow\"]),\"Raise x to an integer power.\")\nP[\"random\"] = R.fn(\"random\",assert(R[\"random\"]),\"Return a random decimal in [0, 1).\")\nP[\"random_int\"] = R.fn(\"random_int\",assert(R[\"random_int\"]),\"Return a random integer in [low, high].\")\nP[\"random_seed\"] = R.fn(\"random_seed\",assert(R[\"random_seed\"]),\"Seed the pseudo-random generator.\")\nP[\"cli_args\"] = R.fn(\"cli_args\",assert(R[\"cli_args\"]),\"Return command line arguments as a list of strings.\")\nP[\"env\"] = R.fn(\"env\",assert(R[\"env\"]),\"Read an environment variable as Option'Str.\")\nP[\"read_file\"] = R.fn(\"read_file\",assert(R[\"read_file\"]),\"Read a whole file as Result'Str'Str.\")\nP[\"write_file\"] = R.fn(\"write_file\",assert(R[\"write_file\"]),\"Write text to a file, returning Ok(true) or Err(message).\")\nP[\"read_stdin\"] = R.fn(\"read_stdin\",assert(R[\"read_stdin\"]),\"Read all of standard input as Result'Str'Str.\")\nP[\"exit\"] = R.fn(\"exit\",assert(R[\"exit\"]),\"Exit the process with an integer status code.\")\nP[\"path_join\"] = R.fn(\"path_join\",assert(R[\"path_join\"]),\"Join two path segments.\")\nP[\"path_dirname\"] = R.fn(\"path_dirname\",assert(R[\"path_dirname\"]),\"Return the directory portion of a path.\")\nP[\"path_basename\"] = R.fn(\"path_basename\",assert(R[\"path_basename\"]),\"Return the final component of a path.\")\nP[\"path_ext\"] = R.fn(\"path_ext\",assert(R[\"path_ext\"]),\"Return the final extension including the dot, or an empty string.\")\n\n\n") end

end
return R.None
end end
error("no matching clause for runtime_bundle") end)
v754["runtime_bundle"] = v755
local v756
v756 = R.fn("main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v757 = R.call(P["cli_args"])
if R.bin("<",R.call(P["len"],v757),R.num("2")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
local v758 = R.call(P["unwrap"],R.call(P["read_file"],R.get(v757,R.num("0"))))
local v759 = R.call(v1["lex"],v758)
local v760 = R.list(v759,R.num("0"),false,R.list())
local v761 = R.call(v47["parse_program"],v760)
local v762 = R.list(R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list())
R.call(v712["resolve_uses"],v761,R.call(P["path_dirname"],R.get(v757,R.num("0"))),v762)
local v763 = R.call(v255["gen_program"],v761,v762)
R.call(P["unwrap"],R.call(P["write_file"],R.get(v757,R.num("1")),R.bin("+",R.bin("+",R.bin("+",R.call(v754["runtime_bundle"]),"\n"),v763),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for main") end)
R.call(v756)

end
