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
local v85
local v86
local v87
v48 = R.fn("fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v88 = R.patternArg(A,K,0,"msg")

do
R.call(R["print"],R.bin("+","simpc: ",v88))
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
local v89 = R.patternArg(A,K,0,"ps")

do
local v90 = R.get(v89,R.num("0"))
local v91 = R.get(v89,R.num("1"))
if R.bin("<",v91,R.call(P["len"],v90)) then
do return R.get(v90,v91) end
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
local v92 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v49,v92),R.num("1")) end

end
return R.None
end end
error("no matching clause for tt") end)
v47["tt"] = v50
v51 = R.fn("tk_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v93 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v49,v93),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk_kind") end)
v47["tk_kind"] = v51
v52 = R.fn("next_tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v94 = R.patternArg(A,K,0,"ps")

do
local v95 = R.get(v94,R.num("0"))
local v96 = R.bin("+",R.get(v94,R.num("1")),R.num("1"))
if R.bin("<",v96,R.call(P["len"],v95)) then
do return R.get(R.get(v95,v96),R.num("1")) end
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
local v97 = R.patternArg(A,K,0,"ps")
local v98 = R.patternArg(A,K,1,"offset")

do
local v99 = R.get(v97,R.num("0"))
local v100 = R.bin("+",R.get(v97,R.num("1")),v98)
if R.bin("<",v100,R.call(P["len"],v99)) then
do return R.get(v99,v100) end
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
local v101 = R.patternArg(A,K,0,"ps")

do
R.set(v101,R.num("1"),R.bin("+",R.get(v101,R.num("1")),R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for adv") end)
v47["adv"] = v54
v55 = R.fn("eat",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v102 = R.patternArg(A,K,0,"ps")
local v103 = R.patternArg(A,K,1,"text")

do
if R.bin("==",R.call(v50,v102),v103) then
R.call(v54,v102)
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
local v104 = R.patternArg(A,K,0,"ps")
local v105 = R.patternArg(A,K,1,"text")

do
if (not R.call(v55,v104,v105)) then
R.call(v48,R.bin("+",R.bin("+",R.bin("+","expected ",v105)," got "),R.call(v50,v104)))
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
local v106 = R.patternArg(A,K,0,"ps")
local v107 = R.patternArg(A,K,1,"kind")

do
if R.bin("!=",R.call(v51,v106),v107) then
R.call(v48,R.bin("+",R.bin("+",R.bin("+","expected ",v107)," token got "),R.call(v51,v106)))
end
R.call(v54,v106)
do return R["None"] end

end
return R.None
end end
error("no matching clause for need_kind") end)
v47["need_kind"] = v57
v58 = R.fn("end_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v108 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v51,v108),"nl") then
R.call(v54,v108)
elseif (R.bin(">",R.call(P["len"],v108),R.num("2")) and R.get(v108,R.num("2"))) then
R.set(v108,R.num("2"),false)
else
R.call(v57,v108,"nl")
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
local v109 = R.patternArg(A,K,0,"oper")

do
if (R.bin("==",v109,"or") or R.bin("==",v109,"||")) then
do return R.num("1") end
end
if (R.bin("==",v109,"and") or R.bin("==",v109,"&&")) then
do return R.num("2") end
end
if (((((R.bin("==",v109,"==") or R.bin("==",v109,"!=")) or R.bin("==",v109,"<")) or R.bin("==",v109,"<=")) or R.bin("==",v109,">")) or R.bin("==",v109,">=")) then
do return R.num("3") end
end
if (R.bin("==",v109,"+") or R.bin("==",v109,"-")) then
do return R.num("4") end
end
if ((R.bin("==",v109,"*") or R.bin("==",v109,"/")) or R.bin("==",v109,"%")) then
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
local v110 = R.patternArg(A,K,0,"ps")

do
local v111 = R.list()
while R.bin("!=",R.call(v51,v110),"eof") do
if R.bin("==",R.call(v51,v110),"nl") then
R.call(v54,v110)
else
R.call(P["push_back"],v111,R.call(v76,v110))
end
end
do return v111 end

end
return R.None
end end
error("no matching clause for parse_program") end)
v47["parse_program"] = v60
v61 = R.fn("parse_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v112 = R.patternArg(A,K,0,"ps")

do
R.call(v57,v112,"nl")
R.call(v57,v112,"indent")
local v113 = R.list()
while (R.bin("!=",R.call(v51,v112),"dedent") and R.bin("!=",R.call(v51,v112),"eof")) do
if R.bin("==",R.call(v51,v112),"nl") then
R.call(v54,v112)
else
R.call(P["push_back"],v113,R.call(v76,v112))
end
end
R.call(v57,v112,"dedent")
do return v113 end

end
return R.None
end end
error("no matching clause for parse_block") end)
v47["parse_block"] = v61
v62 = R.fn("parse_if",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v114 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v114)
local v115 = R.list()
local v116 = R.call(v77,v114)
R.call(v56,v114,":")
local v117 = R.call(v61,v114)
R.call(P["push_back"],v115,R.list(v116,v117))
while R.bin("==",R.call(v50,v114),"elif") do
R.call(v54,v114)
local v118 = R.call(v77,v114)
R.call(v56,v114,":")
local v119 = R.call(v61,v114)
R.call(P["push_back"],v115,R.list(v118,v119))
end
local v120 = R.list()
if R.bin("==",R.call(v50,v114),"else") then
R.call(v54,v114)
R.call(v56,v114,":")
v120 = R.assign(v120,R.call(v61,v114))
end
do return R.list("if",v115,v120) end

end
return R.None
end end
error("no matching clause for parse_if") end)
v47["parse_if"] = v62
v63 = R.fn("parse_while",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v121 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v121)
local v122 = R.call(v77,v121)
R.call(v56,v121,":")
local v123 = R.call(v61,v121)
do return R.list("while",v122,v123) end

end
return R.None
end end
error("no matching clause for parse_while") end)
v47["parse_while"] = v63
v64 = R.fn("parse_pattern_multi",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v124 = R.patternArg(A,K,0,"ps")

do
local v125 = R.call(v67,v124)
if (not R.call(v55,v124,",")) then
do return v125 end
end
local v126 = R.list(v125)
while true do
R.call(P["push_back"],v126,R.call(v67,v124))
if (not R.call(v55,v124,",")) then
break
end
end
do return R.list("ptuple",v126) end

end
return R.None
end end
error("no matching clause for parse_pattern_multi") end)
v47["parse_pattern_multi"] = v64
v65 = R.fn("parse_for",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v127 = R.patternArg(A,K,0,"ps")
local v128 = R.patternArg(A,K,1,"kind")

do
R.call(v54,v127)
local v129 = R.call(v64,v127)
R.call(v56,v127,"in")
local v130 = R.call(v77,v127)
R.call(v56,v127,":")
local v131 = R.call(v61,v127)
if R.bin("==",v128,"efor") then
do return R.list("for",v129,v130,v131,true) end
end
do return R.list("for",v129,v130,v131,false) end

end
return R.None
end end
error("no matching clause for parse_for") end)
v47["parse_for"] = v65
v66 = R.fn("parse_map_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","typ"},false,false) then
local v132 = R.patternArg(A,K,0,"ps")
local v133 = R.patternArg(A,K,1,"typ")

do
local v134 = R.list()
local v135 = R.list()
if (not R.call(v55,v132,"}")) then
while true do
local v136 = R.call(v49,v132)
local v137 = R.get(v136,R.num("0"))
local v138 = R.get(v136,R.num("1"))
if R.bin("==",v137,"atom") then
R.call(v54,v132)
local v139 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v138,R.num("2"),R.call(P["len"],v138))
R.call(P["push_back"],v134,R.list("atom",v139))
if R.call(v55,v132,":") then
R.call(P["push_back"],v135,R.call(v67,v132))
else
R.call(P["push_back"],v135,R.list("pvar",v139))
end
elseif R.bin("==",v137,"str") then
R.call(v54,v132)
R.call(P["push_back"],v134,R.list("str",v138))
R.call(v56,v132,":")
R.call(P["push_back"],v135,R.call(v67,v132))
elseif R.bin("==",v138,"[") then
R.call(v54,v132)
local v140 = R.call(v77,v132)
R.call(v56,v132,"]")
R.call(v56,v132,":")
R.call(P["push_back"],v134,v140)
R.call(P["push_back"],v135,R.call(v67,v132))
elseif R.bin("==",v137,"name") then
R.call(v54,v132)
R.call(P["push_back"],v134,R.list("atom",v138))
if R.call(v55,v132,":") then
R.call(P["push_back"],v135,R.call(v67,v132))
else
R.call(P["push_back"],v135,R.list("pvar",v138))
end
else
R.call(v48,R.bin("+","bad map pattern key ",v138))
break
end
if (not R.call(v55,v132,",")) then
R.call(v56,v132,"}")
break
end
end
end
do return R.list("pmap",v133,v134,v135) end

end
return R.None
end end
error("no matching clause for parse_map_pattern") end)
v47["parse_map_pattern"] = v66
v67 = R.fn("parse_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v141 = R.patternArg(A,K,0,"ps")

do
local v142 = R.call(v49,v141)
local v143 = R.get(v142,R.num("0"))
local v144 = R.get(v142,R.num("1"))
if R.bin("==",v144,"{") then
R.call(v54,v141)
do return R.call(v66,v141,"") end
end
if ((R.bin("==",v143,"name") and R.bin("==",R.call(v52,v141),"%")) and R.bin("==",R.get(R.call(v53,v141,R.num("2")),R.num("1")),"{")) then
R.call(v54,v141)
R.call(v54,v141)
R.call(v54,v141)
do return R.call(v66,v141,v144) end
end
if R.bin("==",v144,"_") then
R.call(v54,v141)
do return R.list("pwild") end
end
if R.bin("==",v143,"num") then
R.call(v54,v141)
do return R.list("plit",R.list("num",v144)) end
end
if (R.bin("==",v144,"^") or R.bin("==",v144,"$")) then
R.call(v54,v141)
local v145 = R.call(v50,v141)
R.call(v54,v141)
do return R.list("plit",R.list("var",v145)) end
end
if R.bin("==",v143,"str") then
R.call(v54,v141)
if ((R.bin("==",R.call(v50,v141),"<>") or R.bin("==",R.call(v50,v141),"+")) or R.bin("==",R.call(v50,v141),"..")) then
R.call(v54,v141)
do return R.list("pprefix",R.list("str",v144),R.call(v67,v141)) end
end
do return R.list("plit",R.list("str",v144)) end
end
if R.bin("==",v143,"atom") then
R.call(v54,v141)
local v146 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v144,R.num("2"),R.call(P["len"],v144))
do return R.list("plit",R.list("atom",v146)) end
end
if (R.bin("==",v144,"true") or R.bin("==",v144,"false")) then
R.call(v54,v141)
do return R.list("plit",R.list("bool",v144)) end
end
if R.bin("==",v144,"None") then
R.call(v54,v141)
do return R.list("plit",R.list("none")) end
end
if R.bin("==",v144,"[") then
R.call(v54,v141)
local v147 = R.list()
local v148 = R.list()
if (not R.call(v55,v141,"]")) then
while true do
R.call(P["push_back"],v147,R.call(v67,v141))
if R.call(v55,v141,"|") then
v148 = R.assign(v148,R.list(R.call(v67,v141)))
R.call(v56,v141,"]")
break
end
if (not R.call(v55,v141,",")) then
R.call(v56,v141,"]")
break
end
end
end
do return R.list("plist",v147,v148) end
end
if R.bin("==",v144,"(") then
R.call(v54,v141)
local v149 = R.list()
if (not R.call(v55,v141,")")) then
while true do
R.call(P["push_back"],v149,R.call(v67,v141))
if (not R.call(v55,v141,",")) then
R.call(v56,v141,")")
break
end
end
end
do return R.list("ptuple",v149) end
end
if R.bin("==",v143,"name") then
R.call(v54,v141)
if R.bin("==",R.call(v50,v141),"(") then
R.call(v54,v141)
local v150 = R.list()
if (not R.call(v55,v141,")")) then
while true do
R.call(P["push_back"],v150,R.call(v67,v141))
if (not R.call(v55,v141,",")) then
R.call(v56,v141,")")
break
end
end
end
do return R.list("ptag",v144,v150) end
end
do return R.list("pvar",v144) end
end
R.call(v48,R.bin("+","bad pattern token ",v144))
do return R.list("pwild") end

end
return R.None
end end
error("no matching clause for parse_pattern") end)
v47["parse_pattern"] = v67
v68 = R.fn("read_annotation",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","mode"},false,false) then
local v151 = R.patternArg(A,K,0,"ps")
local v152 = R.patternArg(A,K,1,"mode")

do
local v153 = R.list()
local v154 = R.num("0")
while true do
local v155 = R.call(v49,v151)
local v156 = R.get(v155,R.num("0"))
local v157 = R.get(v155,R.num("1"))
if (((R.bin("==",v156,"eof") or R.bin("==",v156,"nl")) or R.bin("==",v156,"indent")) or R.bin("==",v156,"dedent")) then
break
end
if R.bin("==",v154,R.num("0")) then
if (R.bin("==",v152,"param") and ((R.bin("==",v157,",") or R.bin("==",v157,")")) or R.bin("==",v157,"\\\\"))) then
break
end
if (R.bin("==",v152,"closure_param") and ((R.bin("==",v157,",") or R.bin("==",v157,"|")) or R.bin("==",v157,")"))) then
break
end
if (R.bin("==",v152,"return") and (R.bin("==",v157,"=") or R.bin("==",v157,"when"))) then
break
end
if (R.bin("==",v152,"decl") and (R.bin("==",v157,"=") or R.bin("==",v157,":="))) then
break
end
end
if ((R.bin("==",v157,"(") or R.bin("==",v157,"[")) or R.bin("==",v157,"{")) then
v154 = R.assign(v154,R.bin("+",v154,R.num("1")))
elseif ((R.bin("==",v157,")") or R.bin("==",v157,"]")) or R.bin("==",v157,"}")) then
v154 = R.assign(v154,R.bin("-",v154,R.num("1")))
end
R.call(P["push_back"],v153,v157)
R.call(v54,v151)
end
do return v153 end

end
return R.None
end end
error("no matching clause for read_annotation") end)
v47["read_annotation"] = v68
v69 = R.fn("parse_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","closing"},false,false) then
local v158 = R.patternArg(A,K,0,"ps")
local v159 = R.patternArg(A,K,1,"closing")

do
R.call(v56,v158,"(")
local v160 = R.list()
local v161 = R.list()
local v162 = R.num("0")
if (not R.call(v55,v158,")")) then
while true do
R.call(P["push_back"],v160,R.call(v67,v158))
R.call(P["push_back"],v161,R.list())
if R.call(v55,v158,":") then
local v163 = R.call(v68,v158,"param")
local v164 = v162
while R.bin("<",v164,R.call(P["len"],v160)) do
R.set(v160,v164,R.list("pann",R.get(v160,v164),v163))
v164 = R.assign(v164,R.bin("+",v164,R.num("1")))
end
v162 = R.assign(v162,R.call(P["len"],v160))
end
if R.call(v55,v158,"\\\\") then
R.set(v161,R.bin("-",R.call(P["len"],v161),R.num("1")),R.list(R.call(v77,v158)))
end
if (not R.call(v55,v158,",")) then
R.call(v56,v158,v159)
break
end
end
end
do return R.list(v160,v161) end

end
return R.None
end end
error("no matching clause for parse_params") end)
v47["parse_params"] = v69
v70 = R.fn("parse_clause_generics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v165 = R.patternArg(A,K,0,"ps")

do
local v166 = R.list()
while R.bin("==",R.call(v50,v165),"'") do
R.call(v54,v165)
local v167 = R.call(v50,v165)
R.call(v54,v165)
R.call(P["push_back"],v166,R.bin("+","'",v167))
end
do return v166 end

end
return R.None
end end
error("no matching clause for parse_clause_generics") end)
v47["parse_clause_generics"] = v70
v71 = R.fn("parse_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v168 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v168)
local v169 = R.call(v50,v168)
R.call(v54,v168)
local v170 = R.list()
while true do
local v171 = R.call(v70,v168)
if R.bin("!=",R.call(v50,v168),"(") then
R.call(v48,"expected function parameters")
break
end
local v172 = R.call(v69,v168,")")
local v173 = R.get(v172,R.num("0"))
local v174 = R.get(v172,R.num("1"))
local v175 = R.list()
if R.call(v55,v168,":") then
v175 = R.assign(v175,R.call(v68,v168,"return"))
end
local v176 = R.list()
if R.call(v55,v168,"when") then
v176 = R.assign(v176,R.list(R.call(v77,v168)))
end
R.call(v56,v168,"=")
local v177 = R.call(v61,v168)
R.call(P["push_back"],v170,R.list(v173,v174,v176,v177,v175,v171))
if (R.bin("==",R.call(v50,v168),"fun") and R.bin("==",R.call(v52,v168),v169)) then
R.call(v54,v168)
R.call(v54,v168)
else
break
end
end
do return R.list("fun",v169,v170) end

end
return R.None
end end
error("no matching clause for parse_function") end)
v47["parse_function"] = v71
v72 = R.fn("parse_typedef",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v178 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v178)
local v179 = R.call(v50,v178)
R.call(v54,v178)
local v180 = R.list()
while R.bin("==",R.call(v50,v178),"'") do
R.call(v54,v178)
R.call(P["push_back"],v180,R.bin("+","'",R.call(v50,v178)))
R.call(v54,v178)
end
R.call(v56,v178,"=")
local v181 = R.call(v68,v178,"typedef")
R.call(v58,v178)
do return R.list("typedef",v179,v180,v181) end

end
return R.None
end end
error("no matching clause for parse_typedef") end)
v47["parse_typedef"] = v72
v73 = R.fn("parse_use",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v182 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v182)
local v183 = R.call(v50,v182)
R.call(v54,v182)
local v184 = "module"
local v185 = R.list()
if R.bin("==",R.call(v50,v182),"...") then
R.call(v54,v182)
v184 = R.assign(v184,"all")
elseif R.call(v55,v182,".") then
if R.bin("==",R.call(v50,v182),"...") then
R.call(v54,v182)
v184 = R.assign(v184,"all")
elseif R.call(v55,v182,"{") then
v184 = R.assign(v184,"group")
if (not R.call(v55,v182,"}")) then
while true do
R.call(P["push_back"],v185,R.call(v50,v182))
R.call(v54,v182)
if (not R.call(v55,v182,",")) then
R.call(v56,v182,"}")
break
end
end
end
else
v184 = R.assign(v184,"member")
R.call(P["push_back"],v185,R.call(v50,v182))
R.call(v54,v182)
end
end
R.call(v58,v182)
do return R.list("use",v183,v184,v185) end

end
return R.None
end end
error("no matching clause for parse_use") end)
v47["parse_use"] = v73
v74 = R.fn("label_active",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","name"},false,false) then
local v186 = R.patternArg(A,K,0,"ps")
local v187 = R.patternArg(A,K,1,"name")

do
if R.bin("<",R.call(P["len"],v186),R.num("4")) then
do return false end
end
for v188 in R.iter(R.get(v186,R.num("3"))) do
if true then
local v189 = v188

if R.bin("==",v189,v187) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_active") end)
v47["label_active"] = v74
v75 = R.fn("scan_top_assign",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","want"},false,false) then
local v190 = R.patternArg(A,K,0,"ps")
local v191 = R.patternArg(A,K,1,"want")

do
local v192 = R.get(v190,R.num("0"))
local v193 = R.get(v190,R.num("1"))
local v194 = R.num("0")
while R.bin("<",v193,R.call(P["len"],v192)) do
local v195 = R.get(v192,v193)
local v196 = R.get(v195,R.num("0"))
local v197 = R.get(v195,R.num("1"))
if (((R.bin("==",v196,"nl") or R.bin("==",v196,"eof")) or R.bin("==",v196,"indent")) or R.bin("==",v196,"dedent")) then
do return false end
end
if (R.bin("==",v194,R.num("0")) and R.bin("==",v197,v191)) then
do return true end
end
if ((R.bin("==",v197,"(") or R.bin("==",v197,"[")) or R.bin("==",v197,"{")) then
v194 = R.assign(v194,R.bin("+",v194,R.num("1")))
elseif ((R.bin("==",v197,")") or R.bin("==",v197,"]")) or R.bin("==",v197,"}")) then
v194 = R.assign(v194,R.bin("-",v194,R.num("1")))
end
v193 = R.assign(v193,R.bin("+",v193,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_top_assign") end)
v47["scan_top_assign"] = v75
v76 = R.fn("parse_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v198 = R.patternArg(A,K,0,"ps")

do
local v199 = R.call(v49,v198)
local v200 = R.get(v199,R.num("1"))
if R.bin("==",v200,"use") then
do return R.call(v73,v198) end
end
if R.bin("==",v200,"typedef") then
do return R.call(v72,v198) end
end
if R.bin("==",v200,"fun") then
do return R.call(v71,v198) end
end
if (((R.bin("==",R.get(v199,R.num("0")),"name") or R.bin("==",v200,"block")) and R.bin("==",R.call(v52,v198),":")) and R.bin("==",R.get(R.call(v53,v198,R.num("2")),R.num("0")),"nl")) then
local v201 = v200
R.call(v54,v198)
R.call(v54,v198)
if R.bin("<",R.call(P["len"],v198),R.num("4")) then
R.call(P["push_back"],v198,R.list())
end
R.call(P["push_back"],R.get(v198,R.num("3")),v201)
local v202 = R.call(v61,v198)
R.call(P["remove"],R.get(v198,R.num("3")),R.bin("-",R.call(P["len"],R.get(v198,R.num("3"))),R.num("1")))
do return R.list("labeled",v201,v202) end
end
if R.bin("==",v200,"if") then
do return R.call(v62,v198) end
end
if R.bin("==",v200,"while") then
do return R.call(v63,v198) end
end
if (R.bin("==",v200,"for") or R.bin("==",v200,"efor")) then
do return R.call(v65,v198,v200) end
end
if R.bin("==",v200,"return") then
R.call(v54,v198)
if R.bin("==",R.call(v51,v198),"nl") then
R.call(v57,v198,"nl")
do return R.list("return",R.list("none")) end
end
local v203 = R.call(v77,v198)
R.call(v58,v198)
do return R.list("return",v203) end
end
if R.bin("==",v200,"break") then
R.call(v54,v198)
if R.bin("==",R.call(v51,v198),"nl") then
R.call(v57,v198,"nl")
do return R.list("break") end
end
local v204 = R.call(v49,v198)
if ((R.bin("==",R.get(v204,R.num("0")),"name") and R.bin("==",R.get(R.call(v53,v198,R.num("1")),R.num("0")),"nl")) and R.call(v74,v198,R.get(v204,R.num("1")))) then
R.call(v54,v198)
R.call(v58,v198)
do return R.list("break_label",R.get(v204,R.num("1"))) end
end
local v205 = R.call(v77,v198)
R.call(v58,v198)
do return R.list("break_value",v205) end
end
if (R.bin("==",R.get(v199,R.num("0")),"name") and R.bin("==",R.call(v52,v198),":=")) then
R.call(v54,v198)
R.call(v54,v198)
local v206 = R.call(v77,v198)
R.call(v58,v198)
do return R.list("decl",v200,v206) end
end
if (R.bin("==",R.get(v199,R.num("0")),"name") and R.bin("==",R.call(v52,v198),":")) then
R.call(v54,v198)
R.call(v54,v198)
local v207 = R.call(v68,v198,"decl")
if R.bin("==",R.call(P["len"],v207),R.num("0")) then
R.call(v48,"empty type annotation")
end
if ((not R.call(v55,v198,"=")) and (not R.call(v55,v198,":="))) then
R.call(v48,"expected = after type annotation")
end
local v208 = R.call(v77,v198)
if ((R.bin(">",R.call(P["len"],v207),R.num("0")) and R.bin("==",R.get(v208,R.num("0")),"maplit")) and R.bin("==",R.get(v208,R.num("1")),"")) then
R.set(v208,R.num("1"),R.get(v207,R.num("0")))
end
R.call(v58,v198)
do return R.list("decl_typed",v200,v207,v208) end
end
if R.call(v75,v198,":=") then
local v209 = R.call(v64,v198)
R.call(v56,v198,":=")
local v210 = R.call(v77,v198)
R.call(v58,v198)
do return R.list("destructure",v209,v210) end
end
local v211 = R.call(v77,v198)
if R.bin("==",R.call(v50,v198),"=") then
R.call(v54,v198)
local v212 = R.call(v77,v198)
R.call(v58,v198)
do return R.list("assign",v211,v212) end
end
R.call(v58,v198)
do return R.list("expr",v211) end

end
return R.None
end end
error("no matching clause for parse_statement") end)
v47["parse_statement"] = v76
v77 = R.fn("parse_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v213 = R.patternArg(A,K,0,"ps")

do
do return R.call(v78,v213,R.num("1")) end

end
return R.None
end end
error("no matching clause for parse_expr") end)
v47["parse_expr"] = v77
v78 = R.fn("parse_binary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","minp"},false,false) then
local v214 = R.patternArg(A,K,0,"ps")
local v215 = R.patternArg(A,K,1,"minp")

do
local v216 = R.call(v79,v214)
while true do
local v217 = R.call(v50,v214)
local v218 = R.call(v59,v217)
if (R.bin("==",v218,R.num("0")) or R.bin("<",v218,v215)) then
break
end
R.call(v54,v214)
local v219 = R.call(v78,v214,R.bin("+",v218,R.num("1")))
v216 = R.assign(v216,R.list("binary",v217,v216,v219))
end
do return v216 end

end
return R.None
end end
error("no matching clause for parse_binary") end)
v47["parse_binary"] = v78
v79 = R.fn("parse_unary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v220 = R.patternArg(A,K,0,"ps")

do
local v221 = R.call(v50,v220)
if ((R.bin("==",v221,"-") or R.bin("==",v221,"not")) or R.bin("==",v221,"!")) then
R.call(v54,v220)
do return R.list("unary",v221,R.call(v79,v220)) end
end
do return R.call(v80,v220) end

end
return R.None
end end
error("no matching clause for parse_unary") end)
v47["parse_unary"] = v79
v80 = R.fn("parse_postfix",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v222 = R.patternArg(A,K,0,"ps")

do
local v223 = R.call(v87,v222)
while true do
if R.bin("==",R.call(v50,v222),"(") then
R.call(v54,v222)
local v224 = R.list()
if (not R.call(v55,v222,")")) then
while true do
R.call(P["push_back"],v224,R.call(v77,v222))
if (not R.call(v55,v222,",")) then
R.call(v56,v222,")")
break
end
end
end
v223 = R.assign(v223,R.list("call",v223,v224))
elseif R.bin("==",R.call(v50,v222),".") then
R.call(v54,v222)
local v225 = R.call(v50,v222)
R.call(v54,v222)
v223 = R.assign(v223,R.list("field",v223,v225))
elseif R.bin("==",R.call(v50,v222),"[") then
R.call(v54,v222)
local v226 = R.call(v77,v222)
R.call(v56,v222,"]")
v223 = R.assign(v223,R.list("index",v223,v226))
elseif R.bin("==",R.call(v50,v222),"?") then
R.call(v54,v222)
v223 = R.assign(v223,R.list("propagate",v223))
else
break
end
end
do return v223 end

end
return R.None
end end
error("no matching clause for parse_postfix") end)
v47["parse_postfix"] = v80
v81 = R.fn("parse_map_entries",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","map_keys","vals"},false,false) then
local v227 = R.patternArg(A,K,0,"ps")
local v228 = R.patternArg(A,K,1,"map_keys")
local v229 = R.patternArg(A,K,2,"vals")

do
while (not R.call(v55,v227,"}")) do
local v230 = R.call(v49,v227)
local v231 = R.get(v230,R.num("0"))
local v232 = R.get(v230,R.num("1"))
if R.bin("==",v231,"atom") then
R.call(v54,v227)
local v233 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v232,R.num("2"),R.call(P["len"],v232))
R.call(P["push_back"],v228,R.list("atom",v233))
if R.call(v55,v227,":") then
R.call(P["push_back"],v229,R.call(v77,v227))
else
R.call(P["push_back"],v229,R.list("var",v233))
end
elseif R.bin("==",v231,"str") then
R.call(v54,v227)
R.call(P["push_back"],v228,R.list("str",v232))
R.call(v56,v227,":")
R.call(P["push_back"],v229,R.call(v77,v227))
elseif R.bin("==",v232,"[") then
R.call(v54,v227)
local v234 = R.call(v77,v227)
R.call(v56,v227,"]")
R.call(v56,v227,":")
R.call(P["push_back"],v228,v234)
R.call(P["push_back"],v229,R.call(v77,v227))
elseif R.bin("==",v231,"name") then
R.call(v54,v227)
R.call(P["push_back"],v228,R.list("atom",v232))
R.call(v56,v227,":")
R.call(P["push_back"],v229,R.call(v77,v227))
else
R.call(v48,R.bin("+","bad map key ",v232))
break
end
if (not R.call(v55,v227,",")) then
R.call(v56,v227,"}")
break
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_map_entries") end)
v47["parse_map_entries"] = v81
v82 = R.fn("parse_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v235 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v51,v235),"nl") then
do return R.list(R.call(v61,v235),true) end
end
local v236 = R.call(v77,v235)
do return R.list(R.list(R.list("expr",v236)),false) end

end
return R.None
end end
error("no matching clause for parse_branch_body") end)
v47["parse_branch_body"] = v82
v83 = R.fn("parse_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v237 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v237)
local v238 = R.list()
local v239 = R.call(v77,v237)
R.call(v56,v237,":")
local v240 = R.call(v82,v237)
R.call(P["push_back"],v238,R.list(v239,R.get(v240,R.num("0"))))
local v241 = R.get(v240,R.num("1"))
while R.bin("==",R.call(v50,v237),"elif") do
R.call(v54,v237)
local v242 = R.call(v77,v237)
R.call(v56,v237,":")
local v243 = R.call(v82,v237)
R.call(P["push_back"],v238,R.list(v242,R.get(v243,R.num("0"))))
v241 = R.assign(v241,R.get(v243,R.num("1")))
end
local v244 = R.list()
if R.bin("==",R.call(v50,v237),"else") then
R.call(v54,v237)
R.call(v56,v237,":")
local v245 = R.call(v82,v237)
v244 = R.assign(v244,R.get(v245,R.num("0")))
v241 = R.assign(v241,R.get(v245,R.num("1")))
end
if v241 then
R.set(v237,R.num("2"),true)
end
do return R.list("ifexpr",v238,v244) end

end
return R.None
end end
error("no matching clause for parse_if_expr") end)
v47["parse_if_expr"] = v83
v84 = R.fn("parse_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v246 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v246)
local v247 = R.list(R.call(v77,v246))
while R.call(v55,v246,",") do
R.call(P["push_back"],v247,R.call(v77,v246))
end
R.call(v56,v246,":")
R.call(v57,v246,"nl")
R.call(v57,v246,"indent")
local v248 = R.list()
while (R.bin("!=",R.call(v51,v246),"dedent") and R.bin("!=",R.call(v51,v246),"eof")) do
if R.bin("==",R.call(v51,v246),"nl") then
R.call(v54,v246)
else
local v249 = R.call(v64,v246)
local v250 = R.list()
if R.call(v55,v246,"when") then
v250 = R.assign(v250,R.list(R.call(v77,v246)))
end
R.call(v56,v246,"=>")
local v251 = R.list()
if R.bin("==",R.call(v51,v246),"nl") then
v251 = R.assign(v251,R.call(v61,v246))
elseif (R.bin("==",R.call(v50,v246),"_") and R.bin("==",R.call(v52,v246),"")) then
R.call(v54,v246)
R.call(v57,v246,"nl")
else
local v252 = R.call(v77,v246)
v251 = R.assign(v251,R.list(R.list("expr",v252)))
R.call(v58,v246)
end
R.call(P["push_back"],v248,R.list(v249,v250,v251))
end
end
R.call(v57,v246,"dedent")
R.set(v246,R.num("2"),true)
do return R.list("matchexpr",v247,v248) end

end
return R.None
end end
error("no matching clause for parse_match_expr") end)
v47["parse_match_expr"] = v84
v85 = R.fn("parse_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v253 = R.patternArg(A,K,0,"ps")
local v254 = R.patternArg(A,K,1,"kind")

do
R.call(v54,v253)
if R.bin("==",v254,"while") then
local v255 = R.call(v77,v253)
R.call(v56,v253,":")
local v256 = R.call(v61,v253)
R.set(v253,R.num("2"),true)
do return R.list("loopexpr","while",v255,R.list(),R.list(),v256) end
end
if (R.bin("==",v254,"for") or R.bin("==",v254,"efor")) then
local v257 = R.call(v64,v253)
R.call(v56,v253,"in")
local v258 = R.call(v77,v253)
R.call(v56,v253,":")
local v259 = R.call(v61,v253)
R.set(v253,R.num("2"),true)
do return R.list("loopexpr",v254,R.list("none"),v257,v258,v259) end
end
R.call(v56,v253,":")
local v260 = R.call(v61,v253)
R.set(v253,R.num("2"),true)
do return R.list("loopexpr","loop",R.list("none"),R.list(),R.list(),v260) end

end
return R.None
end end
error("no matching clause for parse_loop_expr") end)
v47["parse_loop_expr"] = v85
v86 = R.fn("parse_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v261 = R.patternArg(A,K,0,"ps")

do
local v262 = R.list()
if R.call(v55,v261,"}") then
do return v262 end
end
while true do
local v263 = R.call(v49,v261)
local v264 = R.get(v263,R.num("1"))
if R.bin("==",v264,"return") then
R.call(v54,v261)
if (R.bin("==",R.call(v50,v261),"}") or R.bin("==",R.call(v50,v261),";")) then
R.call(P["push_back"],v262,R.list("return",R.list("none")))
else
R.call(P["push_back"],v262,R.list("return",R.call(v77,v261)))
end
elseif R.bin("==",v264,"break") then
R.call(v54,v261)
if (R.bin("==",R.call(v50,v261),"}") or R.bin("==",R.call(v50,v261),";")) then
R.call(P["push_back"],v262,R.list("break"))
else
R.call(P["push_back"],v262,R.list("break_value",R.call(v77,v261)))
end
elseif (R.bin("==",R.get(v263,R.num("0")),"name") and R.bin("==",R.call(v52,v261),":=")) then
R.call(v54,v261)
R.call(v54,v261)
R.call(P["push_back"],v262,R.list("decl",v264,R.call(v77,v261)))
else
local v265 = R.call(v77,v261)
if R.bin("==",R.call(v50,v261),"=") then
R.call(v54,v261)
R.call(P["push_back"],v262,R.list("assign",v265,R.call(v77,v261)))
else
R.call(P["push_back"],v262,R.list("expr",v265))
end
end
if R.call(v55,v261,"}") then
break
end
R.call(v56,v261,";")
if R.call(v55,v261,"}") then
break
end
end
do return v262 end

end
return R.None
end end
error("no matching clause for parse_closure_body") end)
v47["parse_closure_body"] = v86
v87 = R.fn("parse_primary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v266 = R.patternArg(A,K,0,"ps")

do
local v267 = R.call(v49,v266)
local v268 = R.get(v267,R.num("0"))
local v269 = R.get(v267,R.num("1"))
if R.bin("==",v269,"if") then
do return R.call(v83,v266) end
end
if R.bin("==",v269,"match") then
do return R.call(v84,v266) end
end
if (((R.bin("==",v269,"loop") or R.bin("==",v269,"while")) or R.bin("==",v269,"for")) or R.bin("==",v269,"efor")) then
do return R.call(v85,v266,v269) end
end
if R.bin("==",v269,"{") then
R.call(v54,v266)
local v270 = R.list()
local v271 = R.list()
R.call(v81,v266,v270,v271)
do return R.list("maplit","",v270,v271) end
end
if ((R.bin("==",v268,"name") and R.bin("==",R.call(v52,v266),"%")) and R.bin("==",R.get(R.call(v53,v266,R.num("2")),R.num("1")),"{")) then
R.call(v54,v266)
R.call(v54,v266)
R.call(v54,v266)
local v272 = R.list()
local v273 = R.list()
R.call(v81,v266,v272,v273)
do return R.list("maplit",v269,v272,v273) end
end
if R.bin("==",v269,"(") then
R.call(v54,v266)
if R.call(v55,v266,")") then
do return R.list("tuple",R.list()) end
end
local v274 = R.call(v77,v266)
if R.call(v55,v266,")") then
do return v274 end
end
R.call(v56,v266,",")
local v275 = R.list(v274)
if (not R.call(v55,v266,")")) then
while true do
R.call(P["push_back"],v275,R.call(v77,v266))
if (not R.call(v55,v266,",")) then
R.call(v56,v266,")")
break
end
end
end
do return R.list("tuple",v275) end
end
if R.bin("==",v269,"[") then
R.call(v54,v266)
local v276 = R.list()
if (not R.call(v55,v266,"]")) then
while true do
R.call(P["push_back"],v276,R.call(v77,v266))
if (not R.call(v55,v266,",")) then
R.call(v56,v266,"]")
break
end
end
end
do return R.list("list",v276) end
end
if (R.bin("==",v269,"|") or R.bin("==",v269,"||")) then
R.call(v54,v266)
local v277 = R.list()
if (R.bin("==",v269,"|") and (not R.call(v55,v266,"|"))) then
while true do
R.call(P["push_back"],v277,R.call(v67,v266))
if R.call(v55,v266,":") then
while ((R.bin("!=",R.call(v50,v266),",") and R.bin("!=",R.call(v50,v266),"|")) and R.bin("!=",R.call(v50,v266),"")) do
R.call(v54,v266)
end
end
if (not R.call(v55,v266,",")) then
R.call(v56,v266,"|")
break
end
end
end
R.call(v56,v266,"{")
local v278 = R.call(v86,v266)
do return R.list("closure",v277,v278) end
end
R.call(v54,v266)
if R.bin("==",v268,"num") then
do return R.list("num",v269) end
end
if R.bin("==",v268,"str") then
do return R.list("str",v269) end
end
if (R.bin("==",v269,"true") or R.bin("==",v269,"false")) then
do return R.list("bool",v269) end
end
if R.bin("==",v269,"None") then
do return R.list("none") end
end
if R.bin("==",v268,"atom") then
local v279 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v269,R.num("2"),R.call(P["len"],v269))
do return R.list("atom",v279) end
end
if R.bin("==",v268,"name") then
do return R.list("var",v269) end
end
R.call(v48,R.bin("+","unexpected token ",v269))
do return R.list("none") end

end
return R.None
end end
error("no matching clause for parse_primary") end)
v47["parse_primary"] = v87
local v280 = {__module=true}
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
local v293
local v294
local v295
local v296
local v297
local v298
local v299
v281 = R.fn("in_type_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v300 = R.patternArg(A,K,0,"items")
local v301 = R.patternArg(A,K,1,"want")

do
for v302 in R.iter(v300) do
if true then
local v303 = v302

if R.bin("==",v303,v301) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_type_list") end)
v280["in_type_list"] = v281
v282 = R.fn("type_starts_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v304 = R.patternArg(A,K,0,"s")

do
do return (R.bin(">",R.call(P["len"],v304),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v304,R.num("1"),R.num("1")),"'")) end

end
return R.None
end end
error("no matching clause for type_starts_quote") end)
v280["type_starts_quote"] = v282
v283 = R.fn("type_text_slice",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","start","stop"},false,false) then
local v305 = R.patternArg(A,K,0,"items")
local v306 = R.patternArg(A,K,1,"start")
local v307 = R.patternArg(A,K,2,"stop")

do
local v308 = R.list()
local v309 = v306
while (R.bin("<",v309,v307) and R.bin("<",v309,R.call(P["len"],v305))) do
R.call(P["push_back"],v308,R.get(v305,v309))
v309 = R.assign(v309,R.bin("+",v309,R.num("1")))
end
do return v308 end

end
return R.None
end end
error("no matching clause for type_text_slice") end)
v280["type_text_slice"] = v283
v284 = R.fn("normalize_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens"},false,false) then
local v310 = R.patternArg(A,K,0,"tokens")

do
local v311 = R.list()
local v312 = R.num("0")
while R.bin("<",v312,R.call(P["len"],v310)) do
local v313 = R.get(v310,v312)
if ((R.bin("==",v313,"'") and R.bin("<",R.bin("+",v312,R.num("1")),R.call(P["len"],v310))) and R.bin("!=",R.get(v310,R.bin("+",v312,R.num("1"))),"(")) then
R.call(P["push_back"],v311,R.bin("+","'",R.get(v310,R.bin("+",v312,R.num("1")))))
v312 = R.assign(v312,R.bin("+",v312,R.num("2")))
else
R.call(P["push_back"],v311,v313)
v312 = R.assign(v312,R.bin("+",v312,R.num("1")))
end
end
do return v311 end

end
return R.None
end end
error("no matching clause for normalize_type_tokens") end)
v280["normalize_type_tokens"] = v284
v285 = R.fn("find_type_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"aliases","name"},false,false) then
local v314 = R.patternArg(A,K,0,"aliases")
local v315 = R.patternArg(A,K,1,"name")

do
for v316 in R.iter(v314) do
if true then
local v317 = v316

if R.bin("==",R.get(v317,R.num("0")),v315) then
do return v317 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for find_type_alias") end)
v280["find_type_alias"] = v285
v286 = R.fn("alias_param_index",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","tok"},false,false) then
local v318 = R.patternArg(A,K,0,"params")
local v319 = R.patternArg(A,K,1,"tok")

do
local v320 = R.num("0")
while R.bin("<",v320,R.call(P["len"],v318)) do
if R.bin("==",R.get(v318,v320),v319) then
do return v320 end
end
v320 = R.assign(v320,R.bin("+",v320,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for alias_param_index") end)
v280["alias_param_index"] = v286
v287 = R.fn("type_quote_arg",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v321 = R.patternArg(A,K,0,"body")

do
if R.bin("==",R.call(P["len"],v321),R.num("0")) then
do return R.list() end
end
local v322 = false
local v323 = R.num("0")
for v324 in R.iter(v321) do
if true then
local v325 = v324

if (R.bin("==",v325,"(") or R.bin("==",v325,"[")) then
v323 = R.assign(v323,R.bin("+",v323,R.num("1")))
elseif (R.bin("==",v325,")") or R.bin("==",v325,"]")) then
v323 = R.assign(v323,R.bin("-",v323,R.num("1")))
elseif (R.bin("==",v325,"|") and R.bin("==",v323,R.num("0"))) then
v322 = R.assign(v322,true)
end
end end
if (v322 or R.bin("==",R.get(v321,R.num("0")),"(")) then
local v326 = R.list("'","(")
for v327 in R.iter(v321) do
if true then
local v328 = v327

R.call(P["push_back"],v326,v328)
end end
R.call(P["push_back"],v326,")")
do return v326 end
end
if R.call(v282,R.get(v321,R.num("0"))) then
do return v321 end
end
local v329 = R.list(R.bin("+","'",R.get(v321,R.num("0"))))
local v330 = R.num("1")
while R.bin("<",v330,R.call(P["len"],v321)) do
R.call(P["push_back"],v329,R.get(v321,v330))
v330 = R.assign(v330,R.bin("+",v330,R.num("1")))
end
do return v329 end

end
return R.None
end end
error("no matching clause for type_quote_arg") end)
v280["type_quote_arg"] = v287
v288 = R.fn("type_group_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","open_at"},false,false) then
local v331 = R.patternArg(A,K,0,"tokens")
local v332 = R.patternArg(A,K,1,"open_at")

do
local v333 = R.num("0")
local v334 = v332
while R.bin("<",v334,R.call(P["len"],v331)) do
if R.bin("==",R.get(v331,v334),"(") then
v333 = R.assign(v333,R.bin("+",v333,R.num("1")))
elseif R.bin("==",R.get(v331,v334),")") then
v333 = R.assign(v333,R.bin("-",v333,R.num("1")))
if R.bin("==",v333,R.num("0")) then
do return v334 end
end
end
v334 = R.assign(v334,R.bin("+",v334,R.num("1")))
end
do return R.bin("-",R.call(P["len"],v331),R.num("1")) end

end
return R.None
end end
error("no matching clause for type_group_end") end)
v280["type_group_end"] = v288
v289 = R.fn("expand_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars","depth"},false,false) then
local v335 = R.patternArg(A,K,0,"tokens")
local v336 = R.patternArg(A,K,1,"aliases")
local v337 = R.patternArg(A,K,2,"vars")
local v338 = R.patternArg(A,K,3,"depth")

do
if (R.bin(">",v338,R.num("32")) or R.bin("==",R.call(P["len"],v336),R.num("0"))) then
do return v335 end
end
local v339 = R.list()
local v340 = R.num("0")
while R.bin("<",v340,R.call(P["len"],v335)) do
local v341 = R.get(v335,v340)
if ((R.bin("==",v341,"'") and R.bin("<",R.bin("+",v340,R.num("1")),R.call(P["len"],v335))) and R.bin("==",R.get(v335,R.bin("+",v340,R.num("1"))),"(")) then
local v342 = R.call(v288,v335,R.bin("+",v340,R.num("1")))
local v343 = R.call(v283,v335,R.bin("+",v340,R.num("2")),v342)
R.call(P["push_back"],v339,"'")
R.call(P["push_back"],v339,"(")
for v344 in R.iter(R.call(v289,v343,v336,v337,R.bin("+",v338,R.num("1")))) do
if true then
local v345 = v344

R.call(P["push_back"],v339,v345)
end end
R.call(P["push_back"],v339,")")
v340 = R.assign(v340,R.bin("+",v342,R.num("1")))
elseif (R.call(v282,v341) and R.bin(">",R.call(P["len"],v341),R.num("1"))) then
local v346 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v341,R.num("2"),R.call(P["len"],v341))
local v347 = R.list()
if (not R.call(v281,v337,v346)) then
v347 = R.assign(v347,R.call(v285,v336,v346))
end
if (R.bin(">",R.call(P["len"],v347),R.num("0")) and R.bin("==",R.call(P["len"],R.get(v347,R.num("1"))),R.num("0"))) then
local v348 = R.call(v289,R.get(v347,R.num("2")),v336,v337,R.bin("+",v338,R.num("1")))
for v349 in R.iter(R.call(v287,v348)) do
if true then
local v350 = v349

R.call(P["push_back"],v339,v350)
end end
v340 = R.assign(v340,R.bin("+",v340,R.num("1")))
else
R.call(P["push_back"],v339,v341)
v340 = R.assign(v340,R.bin("+",v340,R.num("1")))
end
else
local v351 = R.call(v285,v336,v341)
if R.bin("==",R.call(P["len"],v351),R.num("0")) then
R.call(P["push_back"],v339,v341)
v340 = R.assign(v340,R.bin("+",v340,R.num("1")))
elseif R.bin("==",R.call(P["len"],R.get(v351,R.num("1"))),R.num("0")) then
for v352 in R.iter(R.call(v289,R.get(v351,R.num("2")),v336,v337,R.bin("+",v338,R.num("1")))) do
if true then
local v353 = v352

R.call(P["push_back"],v339,v353)
end end
v340 = R.assign(v340,R.bin("+",v340,R.num("1")))
else
local v354 = R.call(P["len"],R.get(v351,R.num("1")))
local v355 = R.list()
local v356 = R.bin("+",v340,R.num("1"))
while (R.bin("<",R.call(P["len"],v355),v354) and R.bin("<",v356,R.call(P["len"],v335))) do
if ((R.bin("==",R.get(v335,v356),"'") and R.bin("<",R.bin("+",v356,R.num("1")),R.call(P["len"],v335))) and R.bin("==",R.get(v335,R.bin("+",v356,R.num("1"))),"(")) then
local v357 = R.call(v288,v335,R.bin("+",v356,R.num("1")))
R.call(P["push_back"],v355,R.call(v283,v335,v356,R.bin("+",v357,R.num("1"))))
v356 = R.assign(v356,R.bin("+",v357,R.num("1")))
else
R.call(P["push_back"],v355,R.list(R.get(v335,v356)))
v356 = R.assign(v356,R.bin("+",v356,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v355),v354) then
local v358 = R.list()
for v359 in R.iter(R.get(v351,R.num("2"))) do
if true then
local v360 = v359

local v361 = R.call(v286,R.get(v351,R.num("1")),v360)
if R.bin(">=",v361,R.num("0")) then
for v362 in R.iter(R.call(v289,R.get(v355,v361),v336,v337,R.bin("+",v338,R.num("1")))) do
if true then
local v363 = v362

R.call(P["push_back"],v358,v363)
end end
else
R.call(P["push_back"],v358,v360)
end
end end
for v364 in R.iter(R.call(v289,v358,v336,v337,R.bin("+",v338,R.num("1")))) do
if true then
local v365 = v364

R.call(P["push_back"],v339,v365)
end end
v340 = R.assign(v340,v356)
else
R.call(P["push_back"],v339,v341)
v340 = R.assign(v340,R.bin("+",v340,R.num("1")))
end
end
end
end
do return v339 end

end
return R.None
end end
error("no matching clause for expand_type_tokens") end)
v280["expand_type_tokens"] = v289
v290 = R.fn("ts_peek",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v366 = R.patternArg(A,K,0,"ts")

do
local v367 = R.get(v366,R.num("0"))
local v368 = R.get(v366,R.num("1"))
if R.bin("<",v368,R.call(P["len"],v367)) then
do return R.get(v367,v368) end
end
do return "" end

end
return R.None
end end
error("no matching clause for ts_peek") end)
v280["ts_peek"] = v290
v291 = R.fn("ts_next",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v369 = R.patternArg(A,K,0,"ts")

do
local v370 = R.call(v290,v369)
R.set(v369,R.num("1"),R.bin("+",R.get(v369,R.num("1")),R.num("1")))
do return v370 end

end
return R.None
end end
error("no matching clause for ts_next") end)
v280["ts_next"] = v291
v292 = R.fn("parse_type_union",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v371 = R.patternArg(A,K,0,"ts")

do
local v372 = R.list(R.call(v293,v371,R.call(v291,v371)))
while R.bin("==",R.call(v290,v371),"|") do
R.call(v291,v371)
R.call(P["push_back"],v372,R.call(v293,v371,R.call(v291,v371)))
end
if R.bin("==",R.call(P["len"],v372),R.num("1")) then
do return R.get(v372,R.num("0")) end
end
do return R.list("type","|",v372,R.list()) end

end
return R.None
end end
error("no matching clause for parse_type_union") end)
v280["parse_type_union"] = v292
v293 = R.fn("parse_type_from",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts","first"},false,false) then
local v373 = R.patternArg(A,K,0,"ts")
local v374 = R.patternArg(A,K,1,"first")

do
local v375 = R.list()
local v376 = R.list()
local v377 = (((R.bin("==",v374,"List") or R.bin("==",v374,"Option")) or R.bin("==",v374,"Iterable")) or R.bin("==",v374,"Iterator"))
while R.call(v282,R.call(v290,v373)) do
local v378 = R.call(v291,v373)
local v379 = R.list()
if (R.bin("==",v378,"'") and R.bin("==",R.call(v290,v373),"(")) then
R.call(v291,v373)
v379 = R.assign(v379,R.call(v292,v373))
if R.bin("==",R.call(v290,v373),")") then
R.call(v291,v373)
end
elseif v377 then
v379 = R.assign(v379,R.call(v293,v373,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v378,R.num("2"),R.call(P["len"],v378))))
else
v379 = R.assign(v379,R.list("type",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v378,R.num("2"),R.call(P["len"],v378)),R.list(),R.list()))
end
R.call(P["push_back"],v375,v379)
if v377 then
break
end
end
if R.bin("==",R.call(v290,v373),"%") then
R.call(v291,v373)
if R.bin("==",R.call(v290,v373),"{") then
R.call(v291,v373)
end
while (R.bin("!=",R.call(v290,v373),"}") and R.bin("!=",R.call(v290,v373),"")) do
R.call(P["push_back"],v376,R.call(v291,v373))
if R.bin("==",R.call(v290,v373),",") then
R.call(v291,v373)
end
end
if R.bin("==",R.call(v290,v373),"}") then
R.call(v291,v373)
end
end
if R.bin("==",R.call(v290,v373),"?") then
R.call(v291,v373)
v374 = R.assign(v374,R.bin("+",v374,"?"))
end
do return R.list("type",v374,v375,v376) end

end
return R.None
end end
error("no matching clause for parse_type_from") end)
v280["parse_type_from"] = v293
v294 = R.fn("hex_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v380 = R.patternArg(A,K,0,"n")

do
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v380,R.num("1")),R.bin("+",v380,R.num("1"))) end

end
return R.None
end end
error("no matching clause for hex_digit") end)
v280["hex_digit"] = v294
v295 = R.fn("encode_map_key",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"k"},false,false) then
local v381 = R.patternArg(A,K,0,"k")

do
if R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v381,R.num("1"),R.num("1")),"\"") then
do return v381 end
end
local v382 = "s"
local v383 = R.num("2")
local v384 = R.bin("-",R.call(P["len"],v381),R.num("1"))
while R.bin("<=",v383,v384) do
local v385 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v381,v383)
if (R.bin("==",v385,R.num("92")) and R.bin("<=",R.bin("+",v383,R.num("1")),v384)) then
v383 = R.assign(v383,R.bin("+",v383,R.num("1")))
v385 = R.assign(v385,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v381,v383))
if R.bin("==",v385,R.num("110")) then
v385 = R.assign(v385,R.num("10"))
elseif R.bin("==",v385,R.num("116")) then
v385 = R.assign(v385,R.num("9"))
elseif R.bin("==",v385,R.num("114")) then
v385 = R.assign(v385,R.num("13"))
end
end
local v386 = R.num("0")
local v387 = v385
while R.bin(">=",v387,R.num("16")) do
v387 = R.assign(v387,R.bin("-",v387,R.num("16")))
v386 = R.assign(v386,R.bin("+",v386,R.num("1")))
end
v382 = R.assign(v382,R.bin("+",R.bin("+",v382,R.call(v294,v386)),R.call(v294,v387)))
v383 = R.assign(v383,R.bin("+",v383,R.num("1")))
end
do return v382 end

end
return R.None
end end
error("no matching clause for encode_map_key") end)
v280["encode_map_key"] = v295
v296 = R.fn("encode_type_node",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","vars","is_arg"},false,false) then
local v388 = R.patternArg(A,K,0,"node")
local v389 = R.patternArg(A,K,1,"vars")
local v390 = R.patternArg(A,K,2,"is_arg")

do
local v391 = R.get(v388,R.num("1"))
if (v390 and R.call(v281,v389,R.bin("+","'",v391))) then
do return R.bin("+","'",v391) end
end
local v392 = R.get(v388,R.num("2"))
local v393 = R.get(v388,R.num("3"))
if R.bin(">",R.call(P["len"],v393),R.num("0")) then
local v394 = R.list()
for v395 in R.iter(v393) do
if true then
local v396 = v395

R.call(P["push_back"],v394,R.call(v295,v396))
end end
do return R.bin("+",R.bin("+",R.bin("+",v391,"%{"),R.call(P["join"],v394,",")),"}") end
end
if R.bin("==",R.call(P["len"],v392),R.num("0")) then
do return v391 end
end
local v397 = R.list()
for v398 in R.iter(v392) do
if true then
local v399 = v398

R.call(P["push_back"],v397,R.call(v296,v399,v389,true))
end end
if R.bin("==",v391,"|") then
do return R.call(P["join"],v397,"|") end
end
do return R.bin("+",R.bin("+",R.bin("+",v391,"["),R.call(P["join"],v397,",")),"]") end

end
return R.None
end end
error("no matching clause for encode_type_node") end)
v280["encode_type_node"] = v296
v297 = R.fn("type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v400 = R.patternArg(A,K,0,"tokens")
local v401 = R.patternArg(A,K,1,"aliases")
local v402 = R.patternArg(A,K,2,"vars")

do
local v403 = R.call(v284,v400)
do return R.call(v289,v403,v401,v402,R.num("0")) end

end
return R.None
end end
error("no matching clause for type_tokens") end)
v280["type_tokens"] = v297
v298 = R.fn("type_encode",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v404 = R.patternArg(A,K,0,"tokens")
local v405 = R.patternArg(A,K,1,"aliases")
local v406 = R.patternArg(A,K,2,"vars")

do
local v407 = R.call(v297,v404,v405,v406)
if R.bin("==",R.call(P["len"],v407),R.num("0")) then
do return "" end
end
local v408 = R.list(v407,R.num("0"))
local v409 = R.call(v292,v408)
do return R.call(v296,v409,v406,false) end

end
return R.None
end end
error("no matching clause for type_encode") end)
v280["type_encode"] = v298
v299 = R.fn("type_display",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v410 = R.patternArg(A,K,0,"tokens")
local v411 = R.patternArg(A,K,1,"aliases")
local v412 = R.patternArg(A,K,2,"vars")

do
local v413 = R.call(v297,v410,v411,v412)
do return R.call(P["join"],v413,"") end

end
return R.None
end end
error("no matching clause for type_display") end)
v280["type_display"] = v299
local v414 = {__module=true}
local v415
local v416
local v417
local v418
local v419
local v420
local v421
local v422
local v423
local v424
local v425
local v426
local v427
local v428
local v429
local v430
local v431
local v432
local v433
local v434
local v435
local v436
local v437
local v438
local v439
local v440
local v441
local v442
local v443
local v444
local v445
local v446
local v447
local v448
local v449
local v450
local v451
local v452
local v453
local v454
local v455
v415 = R.fn("builtin_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list("Lua","print","str","Some","Ok","Err","filter","map","transform","size","len","empty","all","any","for_each","sum","reduce","fold","collect","enumerate","range","zip","keys","values","at","front","back","capacity","reserve","shrink_to_fit","insert","push_back","push_front","push","append","emplace_back","remove","pop_back","pop_front","pop","erase","clear","resize","extend","assign","slice","swap","reverse","sort","sorted","find_if","find","contains","count","split","join","lower","upper","trim","trim_start","trim_end","starts_with","ends_with","replace","utf8_len","utf8_chars","utf8_slice","is_some","is_none","is_ok","is_err","ok","err","unwrap","unwrap_err","expect","expect_err","unwrap_or","unwrap_or_else","map_err","and_then","or_else","or","ok_or","ok_or_else","is_some_and","is_ok_and","inspect","map_or","map_or_else","flatten","flat_map","filter_map","partition","group_by","unique","take","skip","take_while","skip_while","min_by","max_by","sort_by","index_of","sum_by","entries","has_key","get_or","merge","map_values","put","update","abs","min","max","clamp","floor","ceil","round","gcd","divmod","parse_int","parse_decimal","sqrt","pow","random","random_int","random_seed","cli_args","env","read_file","write_file","read_stdin","exit","path_join","path_dirname","path_basename","path_ext") end

end
return R.None
end end
error("no matching clause for builtin_list") end)
v414["builtin_list"] = v415
v416 = R.fn("in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v456 = R.patternArg(A,K,0,"items")
local v457 = R.patternArg(A,K,1,"want")

do
for v458 in R.iter(v456) do
if true then
local v459 = v458

if R.bin("==",v459,v457) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_list") end)
v414["in_list"] = v416
v417 = R.fn("is_builtin",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v460 = R.patternArg(A,K,0,"name")

do
do return R.call(v416,R.call(v415),v460) end

end
return R.None
end end
error("no matching clause for is_builtin") end)
v414["is_builtin"] = v417
v418 = R.fn("builtin_ref",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v461 = R.patternArg(A,K,0,"name")

do
if (((((R.bin("==",v461,"Lua") or R.bin("==",v461,"print")) or R.bin("==",v461,"str")) or R.bin("==",v461,"Some")) or R.bin("==",v461,"Ok")) or R.bin("==",v461,"Err")) then
do return R.bin("+",R.bin("+","R[",R.call(v431,v461)),"]") end
end
do return R.bin("+",R.bin("+","P[",R.call(v431,v461)),"]") end

end
return R.None
end end
error("no matching clause for builtin_ref") end)
v414["builtin_ref"] = v418
v419 = R.fn("is_user_fn",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v462 = R.patternArg(A,K,0,"name")
local v463 = R.patternArg(A,K,1,"ctx")

do
do return R.call(v416,R.get(v463,R.num("0")),v462) end

end
return R.None
end end
error("no matching clause for is_user_fn") end)
v414["is_user_fn"] = v419
v420 = R.fn("add_local_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"out","name"},false,false) then
local v464 = R.patternArg(A,K,0,"out")
local v465 = R.patternArg(A,K,1,"name")

do
if (not R.call(v416,v464,v465)) then
R.call(P["push_back"],v464,v465)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_local_name") end)
v414["add_local_name"] = v420
v421 = R.fn("collect_pat_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","out"},false,false) then
local v466 = R.patternArg(A,K,0,"pat")
local v467 = R.patternArg(A,K,1,"out")

do
local v468 = R.get(v466,R.num("0"))
if R.bin("==",v468,"pann") then
R.call(v421,R.get(v466,R.num("1")),v467)
elseif R.bin("==",v468,"pvar") then
R.call(v420,v467,R.get(v466,R.num("1")))
elseif R.bin("==",v468,"plist") then
for v469 in R.iter(R.get(v466,R.num("1"))) do
if true then
local v470 = v469

R.call(v421,v470,v467)
end end
for v471 in R.iter(R.get(v466,R.num("2"))) do
if true then
local v472 = v471

R.call(v421,v472,v467)
end end
elseif R.bin("==",v468,"ptag") then
for v473 in R.iter(R.get(v466,R.num("2"))) do
if true then
local v474 = v473

R.call(v421,v474,v467)
end end
elseif R.bin("==",v468,"ptuple") then
for v475 in R.iter(R.get(v466,R.num("1"))) do
if true then
local v476 = v475

R.call(v421,v476,v467)
end end
elseif R.bin("==",v468,"pmap") then
for v477 in R.iter(R.get(v466,R.num("2"))) do
if true then
local v478 = v477

R.call(v422,v478,v467)
end end
for v479 in R.iter(R.get(v466,R.num("3"))) do
if true then
local v480 = v479

R.call(v421,v480,v467)
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_pat_locals") end)
v414["collect_pat_locals"] = v421
v422 = R.fn("collect_expr_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","out"},false,false) then
local v481 = R.patternArg(A,K,0,"node")
local v482 = R.patternArg(A,K,1,"out")

do
local v483 = R.get(v481,R.num("0"))
if R.bin("==",v483,"closure") then
for v484 in R.iter(R.get(v481,R.num("1"))) do
if true then
local v485 = v484

R.call(v421,v485,v482)
end end
R.call(v423,R.get(v481,R.num("2")),v482)
elseif R.bin("==",v483,"ifexpr") then
for v486 in R.iter(R.get(v481,R.num("1"))) do
if true then
local v487 = v486

R.call(v422,R.get(v487,R.num("0")),v482)
R.call(v423,R.get(v487,R.num("1")),v482)
end end
R.call(v423,R.get(v481,R.num("2")),v482)
elseif R.bin("==",v483,"matchexpr") then
for v488 in R.iter(R.get(v481,R.num("1"))) do
if true then
local v489 = v488

R.call(v422,v489,v482)
end end
for v490 in R.iter(R.get(v481,R.num("2"))) do
if true then
local v491 = v490

R.call(v421,R.get(v491,R.num("0")),v482)
for v492 in R.iter(R.get(v491,R.num("1"))) do
if true then
local v493 = v492

R.call(v422,v493,v482)
end end
R.call(v423,R.get(v491,R.num("2")),v482)
end end
elseif R.bin("==",v483,"loopexpr") then
R.call(v422,R.get(v481,R.num("2")),v482)
if R.bin(">",R.call(P["len"],R.get(v481,R.num("3"))),R.num("0")) then
R.call(v421,R.get(v481,R.num("3")),v482)
end
if R.bin(">",R.call(P["len"],R.get(v481,R.num("4"))),R.num("0")) then
R.call(v422,R.get(v481,R.num("4")),v482)
end
R.call(v423,R.get(v481,R.num("5")),v482)
elseif R.bin("==",v483,"call") then
R.call(v422,R.get(v481,R.num("1")),v482)
for v494 in R.iter(R.get(v481,R.num("2"))) do
if true then
local v495 = v494

R.call(v422,v495,v482)
end end
elseif R.bin("==",v483,"field") then
R.call(v422,R.get(v481,R.num("1")),v482)
elseif R.bin("==",v483,"index") then
R.call(v422,R.get(v481,R.num("1")),v482)
R.call(v422,R.get(v481,R.num("2")),v482)
elseif (R.bin("==",v483,"list") or R.bin("==",v483,"tuple")) then
for v496 in R.iter(R.get(v481,R.num("1"))) do
if true then
local v497 = v496

R.call(v422,v497,v482)
end end
elseif R.bin("==",v483,"maplit") then
for v498 in R.iter(R.get(v481,R.num("2"))) do
if true then
local v499 = v498

R.call(v422,v499,v482)
end end
for v500 in R.iter(R.get(v481,R.num("3"))) do
if true then
local v501 = v500

R.call(v422,v501,v482)
end end
elseif R.bin("==",v483,"unary") then
R.call(v422,R.get(v481,R.num("2")),v482)
elseif R.bin("==",v483,"binary") then
R.call(v422,R.get(v481,R.num("2")),v482)
R.call(v422,R.get(v481,R.num("3")),v482)
elseif R.bin("==",v483,"propagate") then
R.call(v422,R.get(v481,R.num("1")),v482)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_expr_locals") end)
v414["collect_expr_locals"] = v422
v423 = R.fn("collect_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v502 = R.patternArg(A,K,0,"stmts")
local v503 = R.patternArg(A,K,1,"out")

do
for v504 in R.iter(v502) do
if true then
local v505 = v504

local v506 = R.get(v505,R.num("0"))
if R.bin("==",v506,"decl") then
R.call(v420,v503,R.get(v505,R.num("1")))
R.call(v422,R.get(v505,R.num("2")),v503)
elseif R.bin("==",v506,"decl_typed") then
R.call(v420,v503,R.get(v505,R.num("1")))
R.call(v422,R.get(v505,R.num("3")),v503)
elseif R.bin("==",v506,"destructure") then
R.call(v421,R.get(v505,R.num("1")),v503)
R.call(v422,R.get(v505,R.num("2")),v503)
elseif R.bin("==",v506,"labeled") then
R.call(v423,R.get(v505,R.num("2")),v503)
elseif R.bin("==",v506,"assign") then
if R.bin("==",R.get(R.get(v505,R.num("1")),R.num("0")),"var") then
R.call(v420,v503,R.get(R.get(v505,R.num("1")),R.num("1")))
end
R.call(v422,R.get(v505,R.num("2")),v503)
elseif R.bin("==",v506,"expr") then
R.call(v422,R.get(v505,R.num("1")),v503)
elseif R.bin("==",v506,"return") then
R.call(v422,R.get(v505,R.num("1")),v503)
elseif R.bin("==",v506,"break_value") then
R.call(v422,R.get(v505,R.num("1")),v503)
elseif R.bin("==",v506,"if") then
for v507 in R.iter(R.get(v505,R.num("1"))) do
if true then
local v508 = v507

R.call(v422,R.get(v508,R.num("0")),v503)
R.call(v423,R.get(v508,R.num("1")),v503)
end end
R.call(v423,R.get(v505,R.num("2")),v503)
elseif R.bin("==",v506,"while") then
R.call(v422,R.get(v505,R.num("1")),v503)
R.call(v423,R.get(v505,R.num("2")),v503)
elseif R.bin("==",v506,"for") then
R.call(v421,R.get(v505,R.num("1")),v503)
R.call(v422,R.get(v505,R.num("2")),v503)
R.call(v423,R.get(v505,R.num("3")),v503)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_stmt_locals") end)
v414["collect_stmt_locals"] = v423
v424 = R.fn("copy_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v509 = R.patternArg(A,K,0,"items")

do
local v510 = R.list()
for v511 in R.iter(v509) do
if true then
local v512 = v511

R.call(P["push_back"],v510,v512)
end end
do return v510 end

end
return R.None
end end
error("no matching clause for copy_list") end)
v414["copy_list"] = v424
v425 = R.fn("ctx_extra",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","idx"},false,false) then
local v513 = R.patternArg(A,K,0,"ctx")
local v514 = R.patternArg(A,K,1,"idx")

do
if R.bin(">",R.call(P["len"],v513),v514) then
do return R.get(v513,v514) end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ctx_extra") end)
v414["ctx_extra"] = v425
v426 = R.fn("child_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","extra"},false,false) then
local v515 = R.patternArg(A,K,0,"ctx")
local v516 = R.patternArg(A,K,1,"extra")

do
local v517 = R.call(v424,R.call(v425,v515,R.num("5")))
for v518 in R.iter(v516) do
if true then
local v519 = v518

R.call(v420,v517,v519)
end end
local v520 = R.call(v424,R.call(v425,v515,R.num("6")))
do return R.list(R.get(v515,R.num("0")),R.get(v515,R.num("1")),R.get(v515,R.num("2")),R.get(v515,R.num("3")),R.get(v515,R.num("4")),v517,v520,R.call(v424,R.call(v425,v515,R.num("7"))),R.call(v424,R.call(v425,v515,R.num("8"))),R.call(v424,R.call(v425,v515,R.num("9")))) end

end
return R.None
end end
error("no matching clause for child_ctx") end)
v414["child_ctx"] = v426
v427 = R.fn("child_label_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v521 = R.patternArg(A,K,0,"ctx")
local v522 = R.patternArg(A,K,1,"label")

do
local v523 = R.call(v424,R.call(v425,v521,R.num("6")))
R.call(P["push_back"],v523,v522)
local v524 = R.call(v424,R.call(v425,v521,R.num("5")))
do return R.list(R.get(v521,R.num("0")),R.get(v521,R.num("1")),R.get(v521,R.num("2")),R.get(v521,R.num("3")),R.get(v521,R.num("4")),v524,v523,R.call(v424,R.call(v425,v521,R.num("7"))),R.call(v424,R.call(v425,v521,R.num("8"))),R.call(v424,R.call(v425,v521,R.num("9")))) end

end
return R.None
end end
error("no matching clause for child_label_ctx") end)
v414["child_label_ctx"] = v427
v428 = R.fn("label_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v525 = R.patternArg(A,K,0,"ctx")
local v526 = R.patternArg(A,K,1,"label")

do
if R.bin("<=",R.call(P["len"],v525),R.num("6")) then
do return false end
end
for v527 in R.iter(R.get(v525,R.num("6"))) do
if true then
local v528 = v527

if R.bin("==",v528,v526) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_present") end)
v414["label_present"] = v428
v429 = R.fn("alias_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v529 = R.patternArg(A,K,0,"name")
local v530 = R.patternArg(A,K,1,"ctx")

do
for v531 in R.iter(R.get(v530,R.num("4"))) do
if true then
local v532 = v531

if R.bin("==",R.get(v532,R.num("0")),v529) then
do return R.get(v532,R.num("1")) end
end
end end
for v533 in R.iter(R.get(v530,R.num("1"))) do
if true then
local v534 = v533

if R.bin("==",R.get(v534,R.num("0")),v529) then
do return R.get(v534,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for alias_target") end)
v414["alias_target"] = v429
v430 = R.fn("module_field_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","field","ctx"},false,false) then
local v535 = R.patternArg(A,K,0,"root")
local v536 = R.patternArg(A,K,1,"field")
local v537 = R.patternArg(A,K,2,"ctx")

do
for v538 in R.iter(R.get(v537,R.num("2"))) do
if true then
local v539 = v538

if R.bin("==",R.get(v539,R.num("0")),v535) then
if R.call(v416,R.get(v539,R.num("1")),v536) then
do return R.bin("+",R.bin("+",R.bin("+","simp_",v535),"__"),v536) end
end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for module_field_target") end)
v414["module_field_target"] = v430
v431 = R.fn("lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v540 = R.patternArg(A,K,0,"s")

do
local v541 = R.list()
R.call(P["push_back"],v541,"\"")
local v542 = R.num("1")
local v543 = R.call(P["len"],v540)
while R.bin("<=",v542,v543) do
local v544 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v540,v542)
if R.bin("==",v544,R.num("34")) then
R.call(P["push_back"],v541,"\\\"")
elseif R.bin("==",v544,R.num("92")) then
R.call(P["push_back"],v541,"\\\\")
elseif R.bin("==",v544,R.num("10")) then
R.call(P["push_back"],v541,"\\n")
elseif R.bin("==",v544,R.num("13")) then
R.call(P["push_back"],v541,"\\r")
elseif R.bin("==",v544,R.num("9")) then
R.call(P["push_back"],v541,"\\t")
else
R.call(P["push_back"],v541,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v540,v542,v542))
end
v542 = R.assign(v542,R.bin("+",v542,R.num("1")))
end
R.call(P["push_back"],v541,"\"")
do return R.call(P["join"],v541,"") end

end
return R.None
end end
error("no matching clause for lua_quote") end)
v414["lua_quote"] = v431
v432 = R.fn("trim_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v545 = R.patternArg(A,K,0,"s")

do
local v546 = R.num("1")
local v547 = R.call(P["len"],v545)
while (R.bin("<=",v546,v547) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v545,v546),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v545,v546),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v545,v546),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v545,v546),R.num("13")))) do
v546 = R.assign(v546,R.bin("+",v546,R.num("1")))
end
while (R.bin(">=",v547,v546) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v545,v547),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v545,v547),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v545,v547),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v545,v547),R.num("13")))) do
v547 = R.assign(v547,R.bin("-",v547,R.num("1")))
end
if R.bin("<",v547,v546) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v545,v546,v547) end

end
return R.None
end end
error("no matching clause for trim_text") end)
v414["trim_text"] = v432
v433 = R.fn("interpolation_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","open_at","last"},false,false) then
local v548 = R.patternArg(A,K,0,"raw")
local v549 = R.patternArg(A,K,1,"open_at")
local v550 = R.patternArg(A,K,2,"last")

do
local v551 = R.num("1")
local v552 = R.bin("+",v549,R.num("1"))
local v553 = R.num("0")
while R.bin("<=",v552,v550) do
local v554 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v548,v552)
if R.bin("!=",v553,R.num("0")) then
if R.bin("==",v554,R.num("92")) then
v552 = R.assign(v552,R.bin("+",v552,R.num("2")))
elseif R.bin("==",v554,v553) then
v553 = R.assign(v553,R.num("0"))
v552 = R.assign(v552,R.bin("+",v552,R.num("1")))
else
v552 = R.assign(v552,R.bin("+",v552,R.num("1")))
end
elseif (R.bin("==",v554,R.num("34")) or R.bin("==",v554,R.num("96"))) then
v553 = R.assign(v553,v554)
v552 = R.assign(v552,R.bin("+",v552,R.num("1")))
elseif R.bin("==",v554,R.num("123")) then
v551 = R.assign(v551,R.bin("+",v551,R.num("1")))
v552 = R.assign(v552,R.bin("+",v552,R.num("1")))
elseif R.bin("==",v554,R.num("125")) then
v551 = R.assign(v551,R.bin("-",v551,R.num("1")))
if R.bin("==",v551,R.num("0")) then
do return v552 end
end
v552 = R.assign(v552,R.bin("+",v552,R.num("1")))
else
v552 = R.assign(v552,R.bin("+",v552,R.num("1")))
end
end
R.call(v47["fail"],"unterminated string interpolation")
do return v550 end

end
return R.None
end end
error("no matching clause for interpolation_end") end)
v414["interpolation_end"] = v433
v434 = R.fn("cg_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","ctx"},false,false) then
local v555 = R.patternArg(A,K,0,"raw")
local v556 = R.patternArg(A,K,1,"ctx")

do
local v557 = R.bin("-",R.call(P["len"],v555),R.num("1"))
local v558 = R.list()
local v559 = R.list()
local v560 = R.num("2")
while R.bin("<=",v560,v557) do
local v561 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v555,v560)
if R.bin("==",v561,R.num("92")) then
if R.bin(">",R.bin("+",v560,R.num("1")),v557) then
R.call(v47["fail"],"unterminated string escape")
end
local v562 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v555,R.bin("+",v560,R.num("1")))
if R.bin("==",v562,R.num("110")) then
R.call(P["push_back"],v559,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("10")))
elseif R.bin("==",v562,R.num("116")) then
R.call(P["push_back"],v559,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("9")))
elseif R.bin("==",v562,R.num("114")) then
R.call(P["push_back"],v559,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("13")))
elseif ((((((R.bin("==",v562,R.num("92")) or R.bin("==",v562,R.num("34"))) or R.bin("==",v562,R.num("39"))) or R.bin("==",v562,R.num("123"))) or R.bin("==",v562,R.num("125"))) or R.bin("==",v562,R.num("36"))) or R.bin("==",v562,R.num("35"))) then
R.call(P["push_back"],v559,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v562))
else
R.call(v47["fail"],R.bin("+","invalid string escape near ",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v555,v560,R.bin("+",v560,R.num("1")))))
end
v560 = R.assign(v560,R.bin("+",v560,R.num("2")))
elseif (R.bin("==",v561,R.num("123")) or (((R.bin("==",v561,R.num("36")) or R.bin("==",v561,R.num("35"))) and R.bin("<=",R.bin("+",v560,R.num("1")),v557)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v555,R.bin("+",v560,R.num("1"))),R.num("123")))) then
local v563 = v560
if (R.bin("==",v561,R.num("36")) or R.bin("==",v561,R.num("35"))) then
v563 = R.assign(v563,R.bin("+",v560,R.num("1")))
end
if R.bin(">",R.call(P["len"],v559),R.num("0")) then
R.call(P["push_back"],v558,R.call(v431,R.call(P["join"],v559,"")))
v559 = R.assign(v559,R.list())
end
local v564 = R.call(v433,v555,v563,v557)
local v565 = R.call(v432,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v555,R.bin("+",v563,R.num("1")),R.bin("-",v564,R.num("1"))))
if R.bin("==",v565,"") then
R.call(v47["fail"],"empty string interpolation")
end
local v566 = R.call(v1["lex"],v565)
local v567 = R.list(v566,R.num("0"),false,R.list())
local v568 = R.call(v47["parse_expr"],v567)
R.call(P["push_back"],v558,R.bin("+",R.bin("+","R.str(",R.call(v439,v568,v556)),")"))
v560 = R.assign(v560,R.bin("+",v564,R.num("1")))
else
R.call(P["push_back"],v559,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v555,v560,v560))
v560 = R.assign(v560,R.bin("+",v560,R.num("1")))
end
end
if R.bin(">",R.call(P["len"],v559),R.num("0")) then
R.call(P["push_back"],v558,R.call(v431,R.call(P["join"],v559,"")))
end
if R.bin("==",R.call(P["len"],v558),R.num("0")) then
do return "\"\"" end
end
if R.bin("==",R.call(P["len"],v558),R.num("1")) then
do return R.get(v558,R.num("0")) end
end
do return R.bin("+",R.bin("+","(",R.call(P["join"],v558," .. ")),")") end

end
return R.None
end end
error("no matching clause for cg_string") end)
v414["cg_string"] = v434
v435 = R.fn("spaces",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"level"},false,false) then
local v569 = R.patternArg(A,K,0,"level")

do
local v570 = R.list()
local v571 = R.num("0")
while R.bin("<",v571,v569) do
R.call(P["push_back"],v570,"    ")
v571 = R.assign(v571,R.bin("+",v571,R.num("1")))
end
do return R.call(P["join"],v570,"") end

end
return R.None
end end
error("no matching clause for spaces") end)
v414["spaces"] = v435
v436 = R.fn("cg_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","body","level","ctx"},false,false) then
local v572 = R.patternArg(A,K,0,"lines")
local v573 = R.patternArg(A,K,1,"body")
local v574 = R.patternArg(A,K,2,"level")
local v575 = R.patternArg(A,K,3,"ctx")

do
local v576 = R.num("0")
while R.bin("<",v576,R.call(P["len"],v573)) do
local v577 = R.get(v573,v576)
if (R.bin("==",v576,R.bin("-",R.call(P["len"],v573),R.num("1"))) and R.bin("==",R.get(v577,R.num("0")),"expr")) then
R.call(P["push_back"],v572,R.bin("+",R.bin("+",R.bin("+",R.call(v435,v574),"do return "),R.call(v439,R.get(v577,R.num("1")),v575))," end"))
else
R.call(v441,v572,v577,v574,v575)
end
v576 = R.assign(v576,R.bin("+",v576,R.num("1")))
end
R.call(P["push_back"],v572,R.bin("+",R.call(v435,v574),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_closure_body") end)
v414["cg_closure_body"] = v436
v437 = R.fn("cg_closure",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v578 = R.patternArg(A,K,0,"node")
local v579 = R.patternArg(A,K,1,"ctx")

do
local v580 = R.get(v578,R.num("1"))
local v581 = R.get(v578,R.num("2"))
local v582 = R.list()
for v583 in R.iter(v580) do
if true then
local v584 = v583

R.call(v421,v584,v582)
end end
R.call(v423,v581,v582)
local v585 = R.call(v426,v579,v582)
R.set(v585,R.num("7"),R.list())
R.set(v585,R.num("8"),R.list())
local v586 = R.list()
for v587 in R.iter(v580) do
if true then
local v588 = v587

R.call(P["push_back"],v586,R.call(v448,v588))
end end
local v589 = R.bin("+",R.bin("+","{",R.call(P["join"],v586,", ")),"}")
local v590 = R.list()
local v591 = R.list()
local v592 = R.list()
local v593 = R.num("0")
while R.bin("<",v593,R.call(P["len"],v580)) do
local v594 = R.call(v448,R.get(v580,v593))
local v595 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v593)),", "),v594),")")
local v596 = R.call(v449,R.get(v580,v593),v595,v592,v585)
if R.bin("!=",R.get(v596,R.num("0")),"true") then
R.call(P["push_back"],v590,R.get(v596,R.num("0")))
end
for v597 in R.iter(R.get(v596,R.num("1"))) do
if true then
local v598 = v597

R.call(P["push_back"],v591,v598)
end end
v593 = R.assign(v593,R.bin("+",v593,R.num("1")))
end
local v599 = R.bin("+",R.bin("+","R.patternArgs(A,K,",v589),",false,false)")
if R.bin(">",R.call(P["len"],v590),R.num("0")) then
v599 = R.assign(v599,R.bin("+",R.bin("+",v599," and "),R.call(P["join"],v590," and ")))
end
local v600 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v431,"<closure>")),",function(...) local A,K=R.args(...)"))
R.call(P["push_back"],v600,"    local G={}")
R.call(P["push_back"],v600,R.bin("+",R.bin("+","    if ",v599)," then"))
for v601 in R.iter(v591) do
if true then
local v602 = v601

R.call(P["push_back"],v600,R.bin("+","        ",v602))
end end
R.call(v436,v600,v581,R.num("3"),v585)
R.call(P["push_back"],v600,"    end")
R.call(P["push_back"],v600,R.bin("+",R.bin("+","    error(",R.call(v431,"no matching clause for <closure>")),")"))
R.call(P["push_back"],v600,"end)")
do return R.call(P["join"],v600,"\n") end

end
return R.None
end end
error("no matching clause for cg_closure") end)
v414["cg_closure"] = v437
v438 = R.fn("cg_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args","ctx"},false,false) then
local v603 = R.patternArg(A,K,0,"args")
local v604 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v603),R.num("0")) then
do return "" end
end
local v605 = R.list()
for v606 in R.iter(v603) do
if true then
local v607 = v606

R.call(P["push_back"],v605,R.call(v439,v607,v604))
end end
do return R.bin("+",", ",R.call(P["join"],v605,", ")) end

end
return R.None
end end
error("no matching clause for cg_args") end)
v414["cg_args"] = v438
v439 = R.fn("cg_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v608 = R.patternArg(A,K,0,"node")
local v609 = R.patternArg(A,K,1,"ctx")

do
local v610 = R.get(v608,R.num("0"))
if R.bin("==",v610,"num") then
do return R.bin("+",R.bin("+","R.num(",R.call(v431,R.get(v608,R.num("1")))),")") end
end
if R.bin("==",v610,"str") then
local v611 = R.get(v608,R.num("1"))
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v611,R.num("1"),R.num("1")),"`") then
local v612 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v611,R.num("2"),R.bin("-",R.call(P["len"],v611),R.num("1")))
do return R.call(v431,v612) end
end
do return R.call(v434,v611,v609) end
end
if R.bin("==",v610,"bool") then
do return R.get(v608,R.num("1")) end
end
if R.bin("==",v610,"none") then
do return "R.None" end
end
if R.bin("==",v610,"atom") then
do return R.bin("+",R.bin("+","R.atom(",R.call(v431,R.get(v608,R.num("1")))),")") end
end
if R.bin("==",v610,"var") then
local v613 = R.get(v608,R.num("1"))
if (R.bin(">",R.call(P["len"],v609),R.num("5")) and R.call(v416,R.get(v609,R.num("5")),v613)) then
do return R.bin("+","v_",v613) end
end
local v614 = R.call(v429,v613,v609)
if R.bin("!=",v614,"") then
do return v614 end
end
if R.call(v419,v613,v609) then
do return R.bin("+","simp_",v613) end
end
if R.call(v417,v613) then
do return R.call(v418,v613) end
end
do return R.bin("+","v_",v613) end
end
if R.bin("==",v610,"list") then
local v615 = R.get(v608,R.num("1"))
local v616 = R.list()
for v617 in R.iter(v615) do
if true then
local v618 = v617

R.call(P["push_back"],v616,R.call(v439,v618,v609))
end end
do return R.bin("+",R.bin("+","R.list(",R.call(P["join"],v616,", ")),")") end
end
if R.bin("==",v610,"tuple") then
local v619 = R.get(v608,R.num("1"))
local v620 = R.list()
for v621 in R.iter(v619) do
if true then
local v622 = v621

R.call(P["push_back"],v620,R.call(v439,v622,v609))
end end
do return R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v620,", ")),")") end
end
if R.bin("==",v610,"propagate") then
do return R.bin("+",R.bin("+","R.propagate(",R.call(v439,R.get(v608,R.num("1")),v609)),")") end
end
if R.bin("==",v610,"field") then
local v623 = R.get(v608,R.num("1"))
if (R.bin("==",R.get(v623,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v609),R.num("5")) and R.call(v416,R.get(v609,R.num("5")),R.get(v623,R.num("1")))))) then
local v624 = R.call(v430,R.get(v623,R.num("1")),R.get(v608,R.num("2")),v609)
if R.bin("!=",v624,"") then
do return v624 end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",R.call(v439,R.get(v608,R.num("1")),v609)),", "),R.call(v431,R.get(v608,R.num("2")))),")") end
end
if R.bin("==",v610,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v439,R.get(v608,R.num("1")),v609)),", "),R.call(v439,R.get(v608,R.num("2")),v609)),")") end
end
if R.bin("==",v610,"call") then
local v625 = R.get(v608,R.num("1"))
if R.bin("==",R.get(v625,R.num("0")),"field") then
local v626 = R.get(v625,R.num("1"))
local v627 = R.get(v625,R.num("2"))
if (R.bin("==",R.get(v626,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v609),R.num("5")) and R.call(v416,R.get(v609,R.num("5")),R.get(v626,R.num("1")))))) then
local v628 = R.call(v430,R.get(v626,R.num("1")),v627,v609)
if R.bin("!=",v628,"") then
do return R.bin("+",R.bin("+",R.bin("+","R.call(",v628),R.call(v438,R.get(v608,R.num("2")),v609)),")") end
end
end
local v629 = R.bin("+","v_",v627)
if (R.bin(">",R.call(P["len"],v609),R.num("5")) and R.call(v416,R.get(v609,R.num("5")),v627)) then
v629 = R.assign(v629,R.bin("+","v_",v627))
else
local v630 = R.call(v429,v627,v609)
if R.bin("!=",v630,"") then
v629 = R.assign(v629,v630)
elseif R.call(v419,v627,v609) then
v629 = R.assign(v629,R.bin("+","simp_",v627))
elseif R.call(v417,v627) then
v629 = R.assign(v629,R.call(v418,v627))
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.dot(",R.call(v439,v626,v609)),", "),R.call(v431,v627)),", "),v629),R.call(v438,R.get(v608,R.num("2")),v609)),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v439,v625,v609)),R.call(v438,R.get(v608,R.num("2")),v609)),")") end
end
if R.bin("==",v610,"closure") then
do return R.call(v437,v608,v609) end
end
if R.bin("==",v610,"maplit") then
local v631 = R.get(v608,R.num("1"))
local v632 = R.get(v608,R.num("2"))
local v633 = R.get(v608,R.num("3"))
local v634 = R.list()
local v635 = R.num("0")
while R.bin("<",v635,R.call(P["len"],v632)) do
R.call(P["push_back"],v634,R.call(v439,R.get(v632,v635),v609))
R.call(P["push_back"],v634,R.call(v439,R.get(v633,v635),v609))
v635 = R.assign(v635,R.bin("+",v635,R.num("1")))
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.map(",R.call(v431,v631)),",{"),R.call(P["join"],v634,",")),"})") end
end
if R.bin("==",v610,"ifexpr") then
do return R.call(v443,v608,v609) end
end
if R.bin("==",v610,"matchexpr") then
do return R.call(v444,v608,v609) end
end
if R.bin("==",v610,"loopexpr") then
do return R.call(v445,v608,v609) end
end
if R.bin("==",v610,"unary") then
local v636 = R.get(v608,R.num("1"))
local v637 = R.call(v439,R.get(v608,R.num("2")),v609)
if (R.bin("==",v636,"not") or R.bin("==",v636,"!")) then
do return R.bin("+",R.bin("+","(not ",v637),")") end
end
if R.bin("==",v636,"-") then
do return R.bin("+",R.bin("+","R.neg(",v637),")") end
end
do return v637 end
end
if R.bin("==",v610,"binary") then
local v638 = R.get(v608,R.num("1"))
local v639 = R.call(v439,R.get(v608,R.num("2")),v609)
local v640 = R.call(v439,R.get(v608,R.num("3")),v609)
if (R.bin("==",v638,"and") or R.bin("==",v638,"&&")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v639)," and "),v640),")") end
end
if (R.bin("==",v638,"or") or R.bin("==",v638,"||")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v639)," or "),v640),")") end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.bin(",R.call(v431,v638)),", "),v639),", "),v640),")") end
end
do return "R.None" end

end
return R.None
end end
error("no matching clause for cg_expr") end)
v414["cg_expr"] = v439
v440 = R.fn("cg_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v641 = R.patternArg(A,K,0,"lines")
local v642 = R.patternArg(A,K,1,"stmts")
local v643 = R.patternArg(A,K,2,"level")
local v644 = R.patternArg(A,K,3,"ctx")

do
for v645 in R.iter(v642) do
if true then
local v646 = v645

R.call(v441,v641,v646,v643,v644)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_body") end)
v414["cg_body"] = v440
v441 = R.fn("cg_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v647 = R.patternArg(A,K,0,"lines")
local v648 = R.patternArg(A,K,1,"node")
local v649 = R.patternArg(A,K,2,"level")
local v650 = R.patternArg(A,K,3,"ctx")

do
local v651 = R.call(v435,v649)
local v652 = R.get(v648,R.num("0"))
if R.bin("==",v652,"decl") then
if R.bin("==",v649,R.num("0")) then
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v651,"v_"),R.get(v648,R.num("1")))," = "),R.call(v439,R.get(v648,R.num("2")),v650)))
else
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v651,"local v_"),R.get(v648,R.num("1")))," = "),R.call(v439,R.get(v648,R.num("2")),v650)))
end
elseif R.bin("==",v652,"decl_typed") then
local v653 = R.call(v280["type_encode"],R.get(v648,R.num("2")),R.call(v425,v650,R.num("9")),R.call(v425,v650,R.num("7")))
local v654 = R.call(v280["type_display"],R.get(v648,R.num("2")),R.call(v425,v650,R.num("9")),R.call(v425,v650,R.num("7")))
local v655 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",R.call(v439,R.get(v648,R.num("3")),v650)),","),R.call(v431,v653)),",nil,"),R.call(v431,v654)),")")
if R.bin("==",v649,R.num("0")) then
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v651,"v_"),R.get(v648,R.num("1")))," = "),v655))
else
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v651,"local v_"),R.get(v648,R.num("1")))," = "),v655))
end
elseif R.bin("==",v652,"destructure") then
R.call(P["push_back"],v647,R.bin("+",R.bin("+",v651,"local _destructure = "),R.call(v439,R.get(v648,R.num("2")),v650)))
local v656 = R.list()
local v657 = R.call(v449,R.get(v648,R.num("1")),"_destructure",v656,v650)
if R.bin("!=",R.get(v657,R.num("0")),"true") then
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v651,"if not ("),R.get(v657,R.num("0"))),") then error("),R.call(v431,"pattern match failed")),") end"))
end
for v658 in R.iter(R.get(v657,R.num("1"))) do
if true then
local v659 = v658

R.call(P["push_back"],v647,R.bin("+",v651,v659))
end end
elseif R.bin("==",v652,"labeled") then
R.call(P["push_back"],v647,R.bin("+",v651,"do"))
R.call(P["push_back"],v647,R.bin("+",v651,"    local unused = (function()"))
local v660 = R.call(v427,v650,R.get(v648,R.num("1")))
R.call(v440,v647,R.get(v648,R.num("2")),R.bin("+",v649,R.num("2")),v660)
R.call(P["push_back"],v647,R.bin("+",v651,"    end)()"))
R.call(P["push_back"],v647,R.bin("+",v651,"end"))
elseif R.bin("==",v652,"break_label") then
if R.call(v428,v650,R.get(v648,R.num("1"))) then
R.call(P["push_back"],v647,R.bin("+",v651,"do return end"))
else
R.call(v47["fail"],R.bin("+","unknown break label ",R.get(v648,R.num("1"))))
end
elseif R.bin("==",v652,"assign") then
local v661 = R.get(v648,R.num("1"))
if R.bin("==",R.get(v661,R.num("0")),"var") then
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v651,"v_"),R.get(v661,R.num("1")))," = "),R.call(v439,R.get(v648,R.num("2")),v650)))
elseif R.bin("==",R.get(v661,R.num("0")),"index") then
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v651,"R.set("),R.call(v439,R.get(v661,R.num("1")),v650)),", "),R.call(v439,R.get(v661,R.num("2")),v650)),", "),R.call(v439,R.get(v648,R.num("2")),v650)),")"))
else
R.call(v47["fail"],"unsupported assignment target")
end
elseif R.bin("==",v652,"expr") then
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",v651,"do local unused = "),R.call(v439,R.get(v648,R.num("1")),v650))," end"))
elseif R.bin("==",v652,"return") then
local v662 = R.call(v439,R.get(v648,R.num("1")),v650)
if R.bin(">",R.call(P["len"],R.call(v425,v650,R.num("8"))),R.num("0")) then
local v663 = R.call(v280["type_encode"],R.get(v650,R.num("8")),R.call(v425,v650,R.num("9")),R.call(v425,v650,R.num("7")))
local v664 = R.call(v280["type_display"],R.get(v650,R.num("8")),R.call(v425,v650,R.num("9")),R.call(v425,v650,R.num("7")))
v662 = R.assign(v662,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",v662),","),R.call(v431,v663)),",G,"),R.call(v431,v664)),")"))
end
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",v651,"do return "),v662)," end"))
elseif R.bin("==",v652,"break") then
R.call(P["push_back"],v647,R.bin("+",v651,"do break end"))
elseif R.bin("==",v652,"break_value") then
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",v651,"do _result = "),R.call(v439,R.get(v648,R.num("1")),v650)),"; break end"))
elseif R.bin("==",v652,"if") then
local v665 = R.get(v648,R.num("1"))
local v666 = R.get(v648,R.num("2"))
local v667 = true
for v668 in R.iter(v665) do
if true then
local v669 = v668

if v667 then
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",v651,"if "),R.call(v439,R.get(v669,R.num("0")),v650))," then"))
v667 = R.assign(v667,false)
else
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",v651,"elseif "),R.call(v439,R.get(v669,R.num("0")),v650))," then"))
end
R.call(v440,v647,R.get(v669,R.num("1")),R.bin("+",v649,R.num("1")),v650)
end end
if R.bin(">",R.call(P["len"],v666),R.num("0")) then
R.call(P["push_back"],v647,R.bin("+",v651,"else"))
R.call(v440,v647,v666,R.bin("+",v649,R.num("1")),v650)
end
R.call(P["push_back"],v647,R.bin("+",v651,"end"))
elseif R.bin("==",v652,"while") then
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",v651,"while "),R.call(v439,R.get(v648,R.num("1")),v650))," do"))
R.call(v440,v647,R.get(v648,R.num("2")),R.bin("+",v649,R.num("1")),v650)
R.call(P["push_back"],v647,R.bin("+",v651,"end"))
elseif R.bin("==",v652,"for") then
local v670 = R.call(v439,R.get(v648,R.num("2")),v650)
if (R.bin(">",R.call(P["len"],v648),R.num("4")) and R.get(v648,R.num("4"))) then
v670 = R.assign(v670,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v670),")"))
end
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",v651,"for _item in R.iter("),v670),") do"))
local v671 = R.list()
local v672 = R.call(v449,R.get(v648,R.num("1")),"_item",v671,v650)
if R.bin("!=",R.get(v672,R.num("0")),"true") then
R.call(P["push_back"],v647,R.bin("+",R.bin("+",R.bin("+",v651,"    if "),R.get(v672,R.num("0")))," then"))
for v673 in R.iter(R.get(v672,R.num("1"))) do
if true then
local v674 = v673

R.call(P["push_back"],v647,R.bin("+",R.bin("+",v651,"        "),v674))
end end
R.call(v440,v647,R.get(v648,R.num("3")),R.bin("+",v649,R.num("2")),v650)
R.call(P["push_back"],v647,R.bin("+",v651,"    end"))
else
for v675 in R.iter(R.get(v672,R.num("1"))) do
if true then
local v676 = v675

R.call(P["push_back"],v647,R.bin("+",R.bin("+",v651,"    "),v676))
end end
R.call(v440,v647,R.get(v648,R.num("3")),R.bin("+",v649,R.num("1")),v650)
end
R.call(P["push_back"],v647,R.bin("+",v651,"end"))
elseif R.bin("==",v652,"fun") then
do return R["None"] end
elseif R.bin("==",v652,"use") then
do return R["None"] end
elseif R.bin("==",v652,"typedef") then
do return R["None"] end
else
R.call(v47["fail"],R.bin("+","unsupported statement ",v652))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_stmt") end)
v414["cg_stmt"] = v441
v442 = R.fn("cg_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v677 = R.patternArg(A,K,0,"lines")
local v678 = R.patternArg(A,K,1,"stmts")
local v679 = R.patternArg(A,K,2,"level")
local v680 = R.patternArg(A,K,3,"ctx")

do
local v681 = R.num("0")
while R.bin("<",v681,R.call(P["len"],v678)) do
if (R.bin("==",v681,R.bin("-",R.call(P["len"],v678),R.num("1"))) and R.bin("==",R.get(R.get(v678,v681),R.num("0")),"expr")) then
R.call(P["push_back"],v677,R.bin("+",R.bin("+",R.bin("+",R.call(v435,v679),"do return "),R.call(v439,R.get(R.get(v678,v681),R.num("1")),v680))," end"))
else
R.call(v441,v677,R.get(v678,v681),v679,v680)
end
v681 = R.assign(v681,R.bin("+",v681,R.num("1")))
end
R.call(P["push_back"],v677,R.bin("+",R.call(v435,v679),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_branch_body") end)
v414["cg_branch_body"] = v442
v443 = R.fn("cg_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v682 = R.patternArg(A,K,0,"node")
local v683 = R.patternArg(A,K,1,"ctx")

do
local v684 = R.list("(function()")
local v685 = R.get(v682,R.num("1"))
local v686 = R.get(v682,R.num("2"))
local v687 = true
for v688 in R.iter(v685) do
if true then
local v689 = v688

if v687 then
R.call(P["push_back"],v684,R.bin("+",R.bin("+","    if ",R.call(v439,R.get(v689,R.num("0")),v683))," then"))
v687 = R.assign(v687,false)
else
R.call(P["push_back"],v684,R.bin("+",R.bin("+","    elseif ",R.call(v439,R.get(v689,R.num("0")),v683))," then"))
end
R.call(v442,v684,R.get(v689,R.num("1")),R.num("2"),v683)
end end
if R.bin(">",R.call(P["len"],v686),R.num("0")) then
R.call(P["push_back"],v684,"    else")
R.call(v442,v684,v686,R.num("2"),v683)
end
R.call(P["push_back"],v684,"    end")
R.call(P["push_back"],v684,"    do return R.None end")
R.call(P["push_back"],v684,"end)()")
do return R.call(P["join"],v684,"\n") end

end
return R.None
end end
error("no matching clause for cg_if_expr") end)
v414["cg_if_expr"] = v443
v444 = R.fn("cg_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v690 = R.patternArg(A,K,0,"node")
local v691 = R.patternArg(A,K,1,"ctx")

do
local v692 = R.list("(function()")
local v693 = R.get(v690,R.num("1"))
local v694 = R.call(v439,R.get(v693,R.num("0")),v691)
if R.bin(">",R.call(P["len"],v693),R.num("1")) then
local v695 = R.list()
for v696 in R.iter(v693) do
if true then
local v697 = v696

R.call(P["push_back"],v695,R.call(v439,v697,v691))
end end
v694 = R.assign(v694,R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v695,", ")),")"))
end
R.call(P["push_back"],v692,R.bin("+","    local _match_val = ",v694))
for v698 in R.iter(R.get(v690,R.num("2"))) do
if true then
local v699 = v698

local v700 = R.get(v699,R.num("0"))
local v701 = R.get(v699,R.num("1"))
local v702 = R.get(v699,R.num("2"))
local v703 = R.list()
local v704 = R.call(v449,v700,"_match_val",v703,v691)
local v705 = R.get(v704,R.num("0"))
local v706 = R.get(v704,R.num("1"))
R.call(P["push_back"],v692,R.bin("+",R.bin("+","    if ",v705)," then"))
for v707 in R.iter(v706) do
if true then
local v708 = v707

R.call(P["push_back"],v692,R.bin("+","        ",v708))
end end
if R.bin(">",R.call(P["len"],v701),R.num("0")) then
R.call(P["push_back"],v692,R.bin("+",R.bin("+","        if ",R.call(v439,R.get(v701,R.num("0")),v691))," then"))
R.call(v442,v692,v702,R.num("3"),v691)
R.call(P["push_back"],v692,"        end")
else
R.call(v442,v692,v702,R.num("2"),v691)
end
R.call(P["push_back"],v692,"    end")
end end
R.call(P["push_back"],v692,"    do return R.None end")
R.call(P["push_back"],v692,"end)()")
do return R.call(P["join"],v692,"\n") end

end
return R.None
end end
error("no matching clause for cg_match_expr") end)
v414["cg_match_expr"] = v444
v445 = R.fn("cg_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v709 = R.patternArg(A,K,0,"node")
local v710 = R.patternArg(A,K,1,"ctx")

do
local v711 = R.list("(function()","    local _result = R.None")
local v712 = R.get(v709,R.num("1"))
local v713 = R.get(v709,R.num("2"))
local v714 = R.get(v709,R.num("3"))
local v715 = R.get(v709,R.num("4"))
local v716 = R.get(v709,R.num("5"))
if R.bin("==",v712,"while") then
R.call(P["push_back"],v711,R.bin("+",R.bin("+","    while ",R.call(v439,v713,v710))," do"))
R.call(v440,v711,v716,R.num("2"),v710)
R.call(P["push_back"],v711,"    end")
elseif R.bin("==",v712,"loop") then
R.call(P["push_back"],v711,"    while true do")
R.call(v440,v711,v716,R.num("2"),v710)
R.call(P["push_back"],v711,"    end")
else
local v717 = R.call(v439,v715,v710)
if R.bin("==",v712,"efor") then
v717 = R.assign(v717,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v717),")"))
end
R.call(P["push_back"],v711,R.bin("+",R.bin("+","    for _item in R.iter(",v717),") do"))
local v718 = R.list()
local v719 = R.call(v449,v714,"_item",v718,v710)
local v720 = R.get(v719,R.num("0"))
local v721 = R.get(v719,R.num("1"))
if R.bin("!=",v720,"true") then
R.call(P["push_back"],v711,R.bin("+",R.bin("+","        if ",v720)," then"))
for v722 in R.iter(v721) do
if true then
local v723 = v722

R.call(P["push_back"],v711,R.bin("+","            ",v723))
end end
R.call(v440,v711,v716,R.num("3"),v710)
R.call(P["push_back"],v711,"        end")
else
for v724 in R.iter(v721) do
if true then
local v725 = v724

R.call(P["push_back"],v711,R.bin("+","        ",v725))
end end
R.call(v440,v711,v716,R.num("2"),v710)
end
R.call(P["push_back"],v711,"    end")
end
R.call(P["push_back"],v711,"    do return _result end")
R.call(P["push_back"],v711,"end)()")
do return R.call(P["join"],v711,"\n") end

end
return R.None
end end
error("no matching clause for cg_loop_expr") end)
v414["cg_loop_expr"] = v445
v446 = R.fn("seen_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"seen","name"},false,false) then
local v726 = R.patternArg(A,K,0,"seen")
local v727 = R.patternArg(A,K,1,"name")

do
for v728 in R.iter(v726) do
if true then
local v729 = v728

if R.bin("==",R.get(v729,R.num("0")),v727) then
do return R.get(v729,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for seen_find") end)
v414["seen_find"] = v446
v447 = R.fn("unwrap_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v730 = R.patternArg(A,K,0,"pat")

do
if R.bin("==",R.get(v730,R.num("0")),"pann") then
do return R.call(v447,R.get(v730,R.num("1"))) end
end
do return v730 end

end
return R.None
end end
error("no matching clause for unwrap_pattern") end)
v414["unwrap_pattern"] = v447
v448 = R.fn("pat_arg_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v731 = R.patternArg(A,K,0,"pat")

do
local v732 = R.call(v447,v731)
if R.bin("==",R.get(v732,R.num("0")),"pvar") then
do return R.call(v431,R.get(v732,R.num("1"))) end
end
do return "false" end

end
return R.None
end end
error("no matching clause for pat_arg_name") end)
v414["pat_arg_name"] = v448
v449 = R.fn("pat_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","val","seen","ctx"},false,false) then
local v733 = R.patternArg(A,K,0,"pat")
local v734 = R.patternArg(A,K,1,"val")
local v735 = R.patternArg(A,K,2,"seen")
local v736 = R.patternArg(A,K,3,"ctx")

do
local v737 = R.get(v733,R.num("0"))
if R.bin("==",v737,"pann") then
local v738 = R.call(v280["type_encode"],R.get(v733,R.num("2")),R.call(v425,v736,R.num("9")),R.call(v425,v736,R.num("7")))
local v739 = R.call(v449,R.get(v733,R.num("1")),v734,v735,v736)
local v740 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternTyped(",v734),", "),R.call(v431,v738)),", G)")
if R.bin("!=",R.get(v739,R.num("0")),"true") then
v740 = R.assign(v740,R.bin("+",R.bin("+",v740," and "),R.get(v739,R.num("0"))))
end
do return R.list(v740,R.get(v739,R.num("1"))) end
end
if R.bin("==",v737,"pwild") then
do return R.list("true",R.list()) end
end
if R.bin("==",v737,"pvar") then
local v741 = R.get(v733,R.num("1"))
local v742 = R.call(v446,v735,v741)
if R.bin("!=",v742,"") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v734),", "),v742),")"),R.list()) end
end
R.call(P["push_back"],v735,R.list(v741,v734))
do return R.list("true",R.list(R.bin("+",R.bin("+",R.bin("+","local v_",v741)," = "),v734))) end
end
if R.bin("==",v737,"plit") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v734),", "),R.call(v439,R.get(v733,R.num("1")),v736)),")"),R.list()) end
end
if R.bin("==",v737,"pprefix") then
local v743 = R.call(v439,R.get(v733,R.num("1")),v736)
local v744 = R.call(v449,R.get(v733,R.num("2")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternAfter(",v734),", "),v743),")"),v735,v736)
local v745 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternPrefix(",v734),", "),v743),")")
if R.bin("!=",R.get(v744,R.num("0")),"true") then
v745 = R.assign(v745,R.bin("+",R.bin("+",v745," and "),R.get(v744,R.num("0"))))
end
do return R.list(v745,R.get(v744,R.num("1"))) end
end
if R.bin("==",v737,"plist") then
local v746 = R.get(v733,R.num("1"))
local v747 = R.get(v733,R.num("2"))
local v748 = R.list()
local v749 = R.list()
if R.bin(">",R.call(P["len"],v747),R.num("0")) then
R.call(P["push_back"],v748,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternList(",v734),", "),R.call(R["str"],R.call(P["len"],v746))),")"))
else
R.call(P["push_back"],v748,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v734),", "),R.call(v431,"List")),", "),R.call(R["str"],R.call(P["len"],v746))),")"))
end
R.call(P["push_back"],v748,R.bin("+",R.bin("+","R.patternShape(",v734),", false)"))
local v750 = R.num("0")
for v751 in R.iter(v746) do
if true then
local v752 = v751

local v753 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v734),", "),R.call(R["str"],v750)),")")
local v754 = R.call(v449,v752,v753,v735,v736)
if R.bin("!=",R.get(v754,R.num("0")),"true") then
R.call(P["push_back"],v748,R.get(v754,R.num("0")))
end
for v755 in R.iter(R.get(v754,R.num("1"))) do
if true then
local v756 = v755

R.call(P["push_back"],v749,v756)
end end
v750 = R.assign(v750,R.bin("+",v750,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v747),R.num("0")) then
local v757 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternRest(",v734),", "),R.call(R["str"],R.call(P["len"],v746))),")")
local v758 = R.call(v449,R.get(v747,R.num("0")),v757,v735,v736)
if R.bin("!=",R.get(v758,R.num("0")),"true") then
R.call(P["push_back"],v748,R.get(v758,R.num("0")))
end
for v759 in R.iter(R.get(v758,R.num("1"))) do
if true then
local v760 = v759

R.call(P["push_back"],v749,v760)
end end
end
do return R.list(R.call(P["join"],v748," and "),v749) end
end
if (R.bin("==",v737,"ptag") or R.bin("==",v737,"ptuple")) then
local v761 = "Tuple"
local v762 = false
if R.bin("==",v737,"ptag") then
v761 = R.assign(v761,R.get(v733,R.num("1")))
v762 = R.assign(v762,true)
end
local v763 = R.get(v733,R.num("1"))
if R.bin("==",v737,"ptag") then
v763 = R.assign(v763,R.get(v733,R.num("2")))
end
local v764 = R.list()
local v765 = R.list()
R.call(P["push_back"],v764,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v734),", "),R.call(v431,v761)),", "),R.call(R["str"],R.call(P["len"],v763))),")"))
if v762 then
R.call(P["push_back"],v764,R.bin("+",R.bin("+","R.patternShape(",v734),", true)"))
else
R.call(P["push_back"],v764,R.bin("+",R.bin("+","R.patternShape(",v734),", false)"))
end
local v766 = R.num("0")
for v767 in R.iter(v763) do
if true then
local v768 = v767

local v769 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v734),", "),R.call(R["str"],v766)),")")
local v770 = R.call(v449,v768,v769,v735,v736)
if R.bin("!=",R.get(v770,R.num("0")),"true") then
R.call(P["push_back"],v764,R.get(v770,R.num("0")))
end
for v771 in R.iter(R.get(v770,R.num("1"))) do
if true then
local v772 = v771

R.call(P["push_back"],v765,v772)
end end
v766 = R.assign(v766,R.bin("+",v766,R.num("1")))
end end
do return R.list(R.call(P["join"],v764," and "),v765) end
end
if R.bin("==",v737,"pmap") then
local v773 = R.get(v733,R.num("1"))
local v774 = R.get(v733,R.num("2"))
local v775 = R.get(v733,R.num("3"))
local v776 = R.list()
local v777 = R.list()
R.call(P["push_back"],v776,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternMap(",v734),", "),R.call(v431,v773)),")"))
local v778 = R.num("0")
while R.bin("<",v778,R.call(P["len"],v774)) do
local v779 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v734),", "),R.call(v439,R.get(v774,v778),v736)),")")
R.call(P["push_back"],v776,R.bin("+",v779," ~= nil"))
local v780 = R.call(v449,R.get(v775,v778),v779,v735,v736)
if R.bin("!=",R.get(v780,R.num("0")),"true") then
R.call(P["push_back"],v776,R.get(v780,R.num("0")))
end
for v781 in R.iter(R.get(v780,R.num("1"))) do
if true then
local v782 = v781

R.call(P["push_back"],v777,v782)
end end
v778 = R.assign(v778,R.bin("+",v778,R.num("1")))
end
do return R.list(R.call(P["join"],v776," and "),v777) end
end
do return R.list("true",R.list()) end

end
return R.None
end end
error("no matching clause for pat_code") end)
v414["pat_code"] = v449
v450 = R.fn("cg_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","clause","level","ctx"},false,false) then
local v783 = R.patternArg(A,K,0,"lines")
local v784 = R.patternArg(A,K,1,"clause")
local v785 = R.patternArg(A,K,2,"level")
local v786 = R.patternArg(A,K,3,"ctx")

do
local v787 = R.get(v784,R.num("0"))
local v788 = R.get(v784,R.num("2"))
local v789 = R.get(v784,R.num("3"))
local v790 = R.list()
for v791 in R.iter(v787) do
if true then
local v792 = v791

R.call(P["push_back"],v790,R.call(v448,v792))
end end
local v793 = R.bin("+",R.bin("+","{",R.call(P["join"],v790,", ")),"}")
local v794 = R.list()
local v795 = R.list()
local v796 = R.list()
R.call(P["push_back"],v794,R.bin("+",R.bin("+","R.patternArgs(A,K,",v793),",false,false)"))
local v797 = R.num("0")
for v798 in R.iter(v787) do
if true then
local v799 = v798

local v800 = R.call(v448,v799)
local v801 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v797)),", "),v800),")")
local v802 = R.call(v449,v799,v801,v796,v786)
if R.bin("!=",R.get(v802,R.num("0")),"true") then
R.call(P["push_back"],v794,R.get(v802,R.num("0")))
end
for v803 in R.iter(R.get(v802,R.num("1"))) do
if true then
local v804 = v803

R.call(P["push_back"],v795,v804)
end end
v797 = R.assign(v797,R.bin("+",v797,R.num("1")))
end end
local v805 = R.call(v435,v785)
local v806 = R.call(v435,R.bin("+",v785,R.num("1")))
local v807 = R.call(v435,R.bin("+",v785,R.num("2")))
R.call(P["push_back"],v783,R.bin("+",v805,"do"))
R.call(P["push_back"],v783,R.bin("+",v806,"local G={}"))
R.call(P["push_back"],v783,R.bin("+",R.bin("+",R.bin("+",v806,"if "),R.call(P["join"],v794," and "))," then"))
for v808 in R.iter(v795) do
if true then
local v809 = v808

R.call(P["push_back"],v783,R.bin("+",v807,v809))
end end
if R.bin(">",R.call(P["len"],v788),R.num("0")) then
R.call(P["push_back"],v783,R.bin("+",R.bin("+",R.bin("+",v807,"if "),R.call(v439,R.get(v788,R.num("0")),v786))," then"))
R.call(v440,v783,v789,R.bin("+",v785,R.num("3")),v786)
R.call(P["push_back"],v783,R.bin("+",R.call(v435,R.bin("+",v785,R.num("3"))),"do return R.None end"))
R.call(P["push_back"],v783,R.bin("+",v807,"end"))
else
R.call(v440,v783,v789,R.bin("+",v785,R.num("2")),v786)
R.call(P["push_back"],v783,R.bin("+",v807,"do return R.None end"))
end
R.call(P["push_back"],v783,R.bin("+",v806,"end"))
R.call(P["push_back"],v783,R.bin("+",v805,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_clause") end)
v414["cg_clause"] = v450
v451 = R.fn("cg_wrappers",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","name","clause","level","ctx"},false,false) then
local v810 = R.patternArg(A,K,0,"lines")
local v811 = R.patternArg(A,K,1,"name")
local v812 = R.patternArg(A,K,2,"clause")
local v813 = R.patternArg(A,K,3,"level")
local v814 = R.patternArg(A,K,4,"ctx")

do
local v815 = R.get(v812,R.num("0"))
local v816 = R.get(v812,R.num("1"))
local v817 = R.call(P["len"],v815)
local v818 = R.neg(R.num("1"))
local v819 = R.num("0")
while R.bin("<",v819,v817) do
if (R.bin(">",R.call(P["len"],R.get(v816,v819)),R.num("0")) and R.bin("<",v818,R.num("0"))) then
v818 = R.assign(v818,v819)
end
v819 = R.assign(v819,R.bin("+",v819,R.num("1")))
end
if R.bin("<",v818,R.num("0")) then
do return R["None"] end
end
local v820 = v818
while R.bin("<",v820,v817) do
local v821 = R.list()
local v822 = R.num("0")
while R.bin("<",v822,v820) do
R.call(P["push_back"],v821,R.call(v448,R.get(v815,v822)))
v822 = R.assign(v822,R.bin("+",v822,R.num("1")))
end
local v823 = R.bin("+",R.bin("+","{",R.call(P["join"],v821,", ")),"}")
local v824 = R.list()
local v825 = R.list()
local v826 = R.list()
R.call(P["push_back"],v824,R.bin("+",R.bin("+","R.patternArgs(A,K,",v823),",false,false)"))
v822 = R.assign(v822,R.num("0"))
while R.bin("<",v822,v820) do
local v827 = R.call(v448,R.get(v815,v822))
local v828 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v822)),", "),v827),")")
local v829 = R.call(v449,R.get(v815,v822),v828,v826,v814)
if R.bin("!=",R.get(v829,R.num("0")),"true") then
R.call(P["push_back"],v824,R.get(v829,R.num("0")))
end
for v830 in R.iter(R.get(v829,R.num("1"))) do
if true then
local v831 = v830

R.call(P["push_back"],v825,v831)
end end
v822 = R.assign(v822,R.bin("+",v822,R.num("1")))
end
local v832 = R.call(v435,v813)
local v833 = R.call(v435,R.bin("+",v813,R.num("1")))
local v834 = R.call(v435,R.bin("+",v813,R.num("2")))
R.call(P["push_back"],v810,R.bin("+",v832,"do"))
R.call(P["push_back"],v810,R.bin("+",v833,"local G={}"))
R.call(P["push_back"],v810,R.bin("+",R.bin("+",R.bin("+",v833,"if "),R.call(P["join"],v824," and "))," then"))
for v835 in R.iter(v825) do
if true then
local v836 = v835

R.call(P["push_back"],v810,R.bin("+",v834,v836))
end end
local v837 = R.list()
v822 = R.assign(v822,R.num("0"))
while R.bin("<",v822,v820) do
local v838 = R.call(v448,R.get(v815,v822))
R.call(P["push_back"],v837,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v822)),", "),v838),")"))
v822 = R.assign(v822,R.bin("+",v822,R.num("1")))
end
local v839 = v820
while R.bin("<",v839,v817) do
local v840 = R.call(v447,R.get(v815,v839))
if R.bin("!=",R.get(v840,R.num("0")),"pvar") then
R.call(v47["fail"],"default parameter must be a simple name")
end
local v841 = R.get(v840,R.num("1"))
local v842 = R.call(v439,R.get(R.get(v816,v839),R.num("0")),v814)
R.call(P["push_back"],v810,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v834,"local v_"),v841)," = "),v842))
R.call(P["push_back"],v837,R.bin("+","v_",v841))
v839 = R.assign(v839,R.bin("+",v839,R.num("1")))
end
local v843 = R.bin("+","R.call(",v811)
if R.bin(">",R.call(P["len"],v837),R.num("0")) then
v843 = R.assign(v843,R.bin("+",R.bin("+",v843,", "),R.call(P["join"],v837,", ")))
end
v843 = R.assign(v843,R.bin("+",v843,")"))
R.call(P["push_back"],v810,R.bin("+",R.bin("+",R.bin("+",v834,"do return "),v843)," end"))
R.call(P["push_back"],v810,R.bin("+",v833,"end"))
R.call(P["push_back"],v810,R.bin("+",v832,"end"))
v820 = R.assign(v820,R.bin("+",v820,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_wrappers") end)
v414["cg_wrappers"] = v451
v452 = R.fn("collect_aliases",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v844 = R.patternArg(A,K,0,"stmts")

do
local v845 = R.list()
for v846 in R.iter(v844) do
if true then
local v847 = v846

if R.bin("==",R.get(v847,R.num("0")),"typedef") then
R.call(P["push_back"],v845,R.list(R.get(v847,R.num("1")),R.get(v847,R.num("2")),R.call(v280["normalize_type_tokens"],R.get(v847,R.num("3")))))
end
end end
do return v845 end

end
return R.None
end end
error("no matching clause for collect_aliases") end)
v414["collect_aliases"] = v452
v453 = R.fn("clause_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","clause"},false,false) then
local v848 = R.patternArg(A,K,0,"ctx")
local v849 = R.patternArg(A,K,1,"clause")

do
local v850 = R.list()
for v851 in R.iter(R.get(v849,R.num("0"))) do
if true then
local v852 = v851

R.call(v421,v852,v850)
end end
for v853 in R.iter(R.get(v849,R.num("1"))) do
if true then
local v854 = v853

if R.bin(">",R.call(P["len"],v854),R.num("0")) then
R.call(v422,R.get(v854,R.num("0")),v850)
end
end end
R.call(v423,R.get(v849,R.num("3")),v850)
local v855 = R.call(v426,v848,v850)
if R.bin(">",R.call(P["len"],v849),R.num("5")) then
R.set(v855,R.num("7"),R.get(v849,R.num("5")))
else
R.set(v855,R.num("7"),R.list())
end
if R.bin(">",R.call(P["len"],v849),R.num("4")) then
R.set(v855,R.num("8"),R.get(v849,R.num("4")))
else
R.set(v855,R.num("8"),R.list())
end
do return v855 end

end
return R.None
end end
error("no matching clause for clause_ctx") end)
v414["clause_ctx"] = v453
v454 = R.fn("cg_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","prefix","ctx"},false,false) then
local v856 = R.patternArg(A,K,0,"lines")
local v857 = R.patternArg(A,K,1,"node")
local v858 = R.patternArg(A,K,2,"prefix")
local v859 = R.patternArg(A,K,3,"ctx")

do
local v860 = R.get(v857,R.num("1"))
local v861 = R.get(v857,R.num("2"))
local v862 = R.bin("+",v858,v860)
R.call(P["push_back"],v856,R.bin("+",R.bin("+",R.bin("+",v862," = R.fn("),R.call(v431,v860)),", function(...) local A,K=R.args(...)"))
for v863 in R.iter(v861) do
if true then
local v864 = v863

local v865 = R.call(v453,v859,v864)
R.call(v450,v856,v864,R.num("1"),v865)
end end
for v866 in R.iter(v861) do
if true then
local v867 = v866

local v868 = R.call(v453,v859,v867)
R.call(v451,v856,v862,v867,R.num("1"),v868)
end end
R.call(P["push_back"],v856,R.bin("+",R.bin("+","    error(",R.call(v431,R.bin("+","no matching clause for ",v860))),")"))
R.call(P["push_back"],v856,"end)")
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun") end)
v414["cg_fun"] = v454
v455 = R.fn("gen_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","ctx"},false,false) then
local v869 = R.patternArg(A,K,0,"stmts")
local v870 = R.patternArg(A,K,1,"ctx")

do
R.set(v870,R.num("0"),R.list())
for v871 in R.iter(v869) do
if true then
local v872 = v871

if R.bin("==",R.get(v872,R.num("0")),"fun") then
R.call(P["push_back"],R.get(v870,R.num("0")),R.get(v872,R.num("1")))
end
end end
local v873 = R.list()
local v874 = R.list()
for v875 in R.iter(v869) do
if true then
local v876 = v875

if (R.bin("==",R.get(v876,R.num("0")),"decl") or R.bin("==",R.get(v876,R.num("0")),"decl_typed")) then
R.call(v420,v874,R.get(v876,R.num("1")))
elseif R.bin("==",R.get(v876,R.num("0")),"destructure") then
R.call(v421,R.get(v876,R.num("1")),v874)
end
end end
for v877 in R.iter(v874) do
if true then
local v878 = v877

R.call(P["push_back"],v873,R.bin("+","local v_",v878))
end end
for v879 in R.iter(R.get(v870,R.num("3"))) do
if true then
local v880 = v879

local v881 = R.get(v880,R.num("0"))
local v882 = R.get(v880,R.num("1"))
R.set(v870,R.num("4"),R.list())
R.set(v870,R.num("5"),R.list())
R.set(v870,R.num("7"),R.list())
R.set(v870,R.num("8"),R.list())
R.set(v870,R.num("9"),R.call(v452,v882))
R.call(v423,v882,R.get(v870,R.num("5")))
for v883 in R.iter(v882) do
if true then
local v884 = v883

if R.bin("==",R.get(v884,R.num("0")),"fun") then
R.call(P["push_back"],R.get(v870,R.num("4")),R.list(R.get(v884,R.num("1")),R.bin("+",R.bin("+",R.bin("+","simp_",v881),"__"),R.get(v884,R.num("1")))))
end
end end
for v885 in R.iter(v882) do
if true then
local v886 = v885

if R.bin("==",R.get(v886,R.num("0")),"fun") then
R.call(v454,v873,v886,R.bin("+",R.bin("+","simp_",v881),"__"),v870)
end
end end
R.set(v870,R.num("4"),R.list())
end end
R.set(v870,R.num("4"),R.list())
R.set(v870,R.num("5"),R.list())
R.set(v870,R.num("7"),R.list())
R.set(v870,R.num("8"),R.list())
R.set(v870,R.num("9"),R.call(v452,v869))
R.call(v423,v869,R.get(v870,R.num("5")))
for v887 in R.iter(v869) do
if true then
local v888 = v887

if R.bin("==",R.get(v888,R.num("0")),"fun") then
R.call(v454,v873,v888,"simp_",v870)
else
R.call(v441,v873,v888,R.num("0"),v870)
end
end end
do return R.call(P["join"],v873,"\n") end

end
return R.None
end end
error("no matching clause for gen_program") end)
v414["gen_program"] = v455
local v889 = {__module=true}
local v890
local v891
local v892
local v893
local v894
v890 = R.fn("module_loaded",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v895 = R.patternArg(A,K,0,"root")
local v896 = R.patternArg(A,K,1,"ctx")

do
for v897 in R.iter(R.get(v896,R.num("3"))) do
if true then
local v898 = v897

if R.bin("==",R.get(v898,R.num("0")),v895) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loaded") end)
v889["module_loaded"] = v890
v891 = R.fn("module_function_names",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v899 = R.patternArg(A,K,0,"root")
local v900 = R.patternArg(A,K,1,"ctx")

do
for v901 in R.iter(R.get(v900,R.num("2"))) do
if true then
local v902 = v901

if R.bin("==",R.get(v902,R.num("0")),v899) then
do return R.get(v902,R.num("1")) end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for module_function_names") end)
v889["module_function_names"] = v891
v892 = R.fn("add_import",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","member","ctx"},false,false) then
local v903 = R.patternArg(A,K,0,"root")
local v904 = R.patternArg(A,K,1,"member")
local v905 = R.patternArg(A,K,2,"ctx")

do
local v906 = R.call(v891,v903,v905)
if (not R.call(v414["in_list"],v906,v904)) then
R.call(v47["fail"],R.bin("+",R.bin("+",R.bin("+","unknown module member ",v903),"."),v904))
end
R.call(P["push_back"],R.get(v905,R.num("1")),R.list(v904,R.bin("+",R.bin("+",R.bin("+","simp_",v903),"__"),v904)))
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_import") end)
v889["add_import"] = v892
v893 = R.fn("load_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir","ctx"},false,false) then
local v907 = R.patternArg(A,K,0,"root")
local v908 = R.patternArg(A,K,1,"dir")
local v909 = R.patternArg(A,K,2,"ctx")

do
if R.call(v890,v907,v909) then
do return R["None"] end
end
local v910 = R.bin("+",R.bin("+",R.bin("+",v908,"/"),v907),".simp")
local v911 = R.call(P["unwrap"],R.call(P["read_file"],v910))
local v912 = R.call(v1["lex"],v911)
local v913 = R.list(v912,R.num("0"),false,R.list())
local v914 = R.call(v47["parse_program"],v913)
local v915 = R.list()
for v916 in R.iter(v914) do
if true then
local v917 = v916

if R.bin("==",R.get(v917,R.num("0")),"fun") then
R.call(P["push_back"],v915,R.get(v917,R.num("1")))
end
end end
R.call(P["push_back"],R.get(v909,R.num("3")),R.list(v907,v914))
R.call(P["push_back"],R.get(v909,R.num("2")),R.list(v907,v915))
R.call(v894,v914,v908,v909)
do return R["None"] end

end
return R.None
end end
error("no matching clause for load_module") end)
v889["load_module"] = v893
v894 = R.fn("resolve_uses",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx"},false,false) then
local v918 = R.patternArg(A,K,0,"stmts")
local v919 = R.patternArg(A,K,1,"dir")
local v920 = R.patternArg(A,K,2,"ctx")

do
for v921 in R.iter(v918) do
if true then
local v922 = v921

if R.bin("==",R.get(v922,R.num("0")),"use") then
local v923 = R.get(v922,R.num("1"))
local v924 = R.get(v922,R.num("2"))
local v925 = R.get(v922,R.num("3"))
R.call(v893,v923,v919,v920)
if R.bin("==",v924,"all") then
local v926 = R.call(v891,v923,v920)
for v927 in R.iter(v926) do
if true then
local v928 = v927

R.call(P["push_back"],R.get(v920,R.num("1")),R.list(v928,R.bin("+",R.bin("+",R.bin("+","simp_",v923),"__"),v928)))
end end
elseif (R.bin("==",v924,"group") or R.bin("==",v924,"member")) then
for v929 in R.iter(v925) do
if true then
local v930 = v929

R.call(v892,v923,v930,v920)
end end
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses") end)
v889["resolve_uses"] = v894
local v931 = {__module=true}
local v932
v932 = R.fn("runtime_bundle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","local R = {}\ndo\nlocal unpack = table.unpack or unpack\nlocal function pack(...) return {n = select('#', ...), ...} end\nlocal atoms = {}\nfunction R.atom(name)\n    if not atoms[name] then atoms[name] = {kind='Atom', name=name} end\n    return atoms[name]\nend\nfunction R.list(...) return {kind='List', ...} end\nfunction R.tuple(...) return {kind='Tuple', ...} end\nR.None = {kind='None', tag=true}\nfunction R.tag(name, ...)\n    if name == 'None' and select('#', ...) == 0 then return R.None end\n    return {kind=name, tag=true, ...}\nend\nfunction R.Ok(...) return R.tag('Ok', ...) end\nfunction R.Err(...) return R.tag('Err', ...) end\nfunction R.Some(...) return R.tag('Some', ...) end\n\n-- Numeric hooks are installed by the next chunk, not at runtime initialization.\nlocal function numeric(v) return R.numeric and R.numeric(v) or type(v)=='number' end\nlocal function less(a,b)\n    if R.compare and numeric(a) and numeric(b) then return R.compare(a,b)<0 end\n    return a<b\nend\nlocal function add(a,b)\n    if R.arith and numeric(a) and numeric(b) then return R.arith('+',a,b) end\n    return a+b\nend\nlocal function key(k)\n    if numeric(k) then return 'n' .. (R.numberKey and R.numberKey(k) or tostring(k)) end\n    if type(k)=='string' then return 's' .. k end\n    return k\nend\nlocal function index(i)\n    if type(i) ~= 'number' and numeric(i) then i = tonumber(R.numberKey(i)) end\n    assert(type(i)=='number' and i >= 0 and i % 1 == 0, 'expected nonnegative integer index')\n    return i\nend\n-- Keep index arithmetic separate: clx otherwise evaluates it for nonnumeric map keys.\nfunction R.offset(k) return index(k)+1 end\nfunction R.map(name, flat)\n    if type(name) ~= 'string' then return R.transform(name, flat) end\n    local m = {kind=name=='' and 'Map' or name, entries={}, order={}}\n    assert(#flat % 2 == 0, 'expected key/value pairs')\n    for i=1,#flat,2 do R.set(m, flat[i], flat[i+1]) end\n    return m\nend\nfunction R.get(o, k)\n    if type(o)=='string' then\n        local i = R.offset(k)\n        if i <= #o then return o:sub(i,i) end\n        return nil\n    end\n    if o.entries then\n        local e = o.entries[key(k)]\n        if e then return e.value end\n        return nil\n    end\n    if numeric(k) then return o[R.offset(k)] end\n    return o[k]\nend\nfunction R.set(o, k, v)\n    assert(v ~= nil, 'use None instead of nil')\n    if o.entries then\n        local id = key(k)\n        local e = o.entries[id]\n        if not e then\n            e = {key=k}\n            o.entries[id], o.order[#o.order+1] = e, e\n        end\n        e.value = v\n    else\n        local i = R.offset(k)\n        assert(o.kind=='List' and i <= #o, 'invalid list assignment')\n        o[i] = v\n    end\n    return v\nend\nfunction R.len(o) return type(o)=='table' and o.order and #o.order or #o end\nR.size = R.len\nfunction R.empty(o) return R.len(o)==0 end\nfunction R.is(o, kind, n)\n    return type(o)=='table' and o.kind==kind and (n==nil or R.len(o)==n)\nend\nlocal function equal(a,b,seen)\n    if rawequal(a,b) then return true end\n    if numeric(a) or numeric(b) then return numeric(a) and numeric(b) and key(a)==key(b) end\n    if type(a)~='table' or type(b)~='table' or not a.kind or a.kind~=b.kind then return false end\n    if a.tag~=b.tag or (not a.entries)~=(not b.entries) then return false end\n    if not (a.entries or a.tag or a.kind=='List' or a.kind=='Tuple') then return false end\n    if R.len(a)~=R.len(b) then return false end\n    if seen[a] and seen[a][b] then return true end\n    seen[a] = seen[a] or {}\n    seen[a][b] = true\n    if a.entries then\n        for id,e in pairs(a.entries) do\n            if not b.entries[id] or not equal(e.value,b.entries[id].value,seen) then return false end\n        end\n    else\n        for i=1,#a do if not equal(a[i],b[i],seen) then return false end end\n    end\n    return true\nend\nfunction R.eq(a,b) return equal(a,b,{}) end\nlocal function render(v,active)\n    if numeric(v) then return R.numberKey(v) end\n    if type(v)~='table' or not v.kind then return tostring(v) end\n    if active[v] then return '...' end\n    active[v] = true\n    local parts, left, right = {}, '(', ')'\n    if v.entries then\n        left, right = (v.kind=='Map' and '' or v.kind)..'{', '}'\n        for i,e in ipairs(v.order) do parts[i]=render(e.key,active)..': '..render(e.value,active) end\n    else\n        if v.tag then\n            left = v.kind..'('\n            if #v==0 then left,right=v.kind,'' end\n        elseif v.kind=='List' then left,right='[',']'\n        elseif v.kind=='Atom' then left,right='@'..v.name,''\n        elseif v.kind~='Tuple' then left,right='<'..v.kind..'>','' end\n        for i=1,#v do parts[i]=render(v[i],active) end\n    end\n    active[v]=nil\n    return left..table.concat(parts,', ')..right\nend\nfunction R.str(v) return render(v,{}) end\nfunction R.print(...)\n    local out = {}\n    for i=1,select('#',...) do out[i]=R.str(select(i,...)) end\n    print(table.concat(out,' '))\nend\n\nlocal tasks,current={},nil\nfunction R.generator(fn)\n    -- Capture a stable frame, not a parameter slot reused by clx on suspension.\n    local state={fn=fn}\n    local co = coroutine.create(function() state.fn(coroutine.yield) end)\n    return {kind='Generator', nextValue=function()\n        if coroutine.status(co)=='dead' then return nil end\n        while true do\n            local ok,v = coroutine.resume(co)\n            if not ok then error(v,0) end\n            if coroutine.status(co)=='dead' then return nil end\n            if not (current and current.wait) then return v end\n            -- Forward scheduler suspension through nested generator frames.\n            coroutine.yield()\n        end\n    end}\nend\nfunction R.iter(o)\n    if type(o)=='function' then return o end\n    if type(o)=='string' then return o:gmatch('.') end\n    if o.nextValue then return o.nextValue end\n    local i=0\n    return function()\n        i=i+1\n        if o.entries then\n            local e=o.order[i]\n            if e then return R.tuple(e.key,e.value) end\n            return nil\n        end\n        return o[i]\n    end\nend\nfunction R.enumerate(o,start)\n    return R.generator(function(emit)\n        local i=start or 0\n        for x in R.iter(o) do emit(R.tuple(i,x)); i=i+1 end\n    end)\nend\nfunction R.range(first,last,step)\n    if last==nil then first,last=0,first end\n    step=step or 1\n    assert(not R.eq(step,0),'zero range step')\n    return R.generator(function(emit)\n        local i, up=first,less(0,step)\n        while (up and less(i,last)) or (not up and less(last,i)) do\n            emit(i)\n            i=add(i,step)\n        end\n    end)\nend\nfunction R.collect(o)\n    local a=R.list()\n    for x in R.iter(o) do a[#a+1]=x end\n    return a\nend\nfunction R.transform(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then return R.Some(f(o[1])) end\n    if R.is(o,'Ok',1) then return R.Ok(f(o[1])) end\n    if R.is(o,'Err',1) then return o end\n    local a=R.list()\n    for x in R.iter(o) do R.push_back(a,f(x)) end\n    return a\nend\nfunction R.filter(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then if f(o[1]) then return o end return R.None end\n    local a=R.list()\n    for x in R.iter(o) do if f(x) then a[#a+1]=x end end\n    return a\nend\nfunction R.reduce(o,f,init)\n    local acc=init\n    for x in R.iter(o) do\n        if acc==nil then acc=x else acc=f(acc,x) end\n    end\n    return acc\nend\nfunction R.fold(o,init,f) return R.reduce(o,f,init) end\nfunction R.for_each(o,f) for x in R.iter(o) do f(x) end end\nR.foreach=R.for_each\nfunction R.any(o,f) for x in R.iter(o) do if f(x) then return true end end return false end\nfunction R.all(o,f) for x in R.iter(o) do if not f(x) then return false end end return true end\nfunction R.sum(o) return R.reduce(o,add,0) end\nfunction R.zip(a,b)\n    if a==R.None or R.is(a,'Some',1) or b==R.None or R.is(b,'Some',1) then\n        if R.is(a,'Some',1) and R.is(b,'Some',1) then return R.Some(R.tuple(a[1],b[1])) end\n        return R.None\n    end\n    local nextB=R.iter(b)\n    local out=R.list()\n    for x in R.iter(a) do\n        local y=nextB()\n        if y==nil then break end\n        out[#out+1]=R.tuple(x,y)\n    end\n    return out\nend\nfunction R.keys(m) return R.transform(m,function(p) return p[1] end) end\nfunction R.values(m) return R.transform(m,function(p) return p[2] end) end\n\n-- Vector capacity is a logical high-water mark; Lua manages physical storage.\nlocal function bound(a,i)\n    i=index(i)\n    assert(i<=#a,'index out of bounds')\n    return i\nend\nfunction R.at(a,i)\n    local v=R.get(a,i)\n    assert(v~=nil,'index out of bounds')\n    return v\nend\nfunction R.front(a) return R.at(a,0) end\nfunction R.back(a) return R.at(a,#a-1) end\nfunction R.capacity(a) return math.max(#a,a.cap or 0) end\nfunction R.reserve(a,n) a.cap=math.max(R.capacity(a),index(n)); return a end\nfunction R.shrink_to_fit(a) a.cap=#a; return a end\nfunction R.insert(a,i,v)\n    assert(v~=nil,'cannot insert nil')\n    table.insert(a,bound(a,i)+1,v)\n    return a\nend\nfunction R.push_back(a,v) return R.insert(a,#a,v) end\nfunction R.push_front(a,v) return R.insert(a,0,v) end\nR.push,R.append,R.emplace_back=R.push_back,R.push_back,R.push_back\nfunction R.remove(a,i)\n    R.reserve(a,#a)\n    R.at(a,i)\n    return table.remove(a,index(i)+1)\nend\nfunction R.pop_back(a) return R.remove(a,#a-1) end\nfunction R.pop_front(a) return R.remove(a,0) end\nR.pop=R.pop_back\nfunction R.erase(a,i,j)\n    if a.entries then\n        local id=key(i)\n        for p,e in ipairs(a.order) do\n            if e==a.entries[id] then table.remove(a.order,p); a.entries[id]=nil; break end\n        end\n        return a\n    end\n    i=bound(a,i)\n    j=bound(a,j or i+1)\n    assert(j>=i,'reversed erase range')\n    R.reserve(a,#a)\n    for p=i+1,#a do a[p]=a[p+j-i] end\n    return a\nend\nfunction R.clear(a)\n    if a.entries then a.entries,a.order={},{}; return a end\n    return R.erase(a,0,#a)\nend\nfunction R.resize(a,n,v)\n    n=index(n)\n    if n<#a then return R.erase(a,n,#a) end\n    if v==nil then v=R.None end\n    for i=#a+1,n do a[i]=v end\n    return a\nend\nfunction R.extend(a,b)\n    if a==b then b=R.collect(b) end\n    for x in R.iter(b) do a[#a+1]=x end\n    return a\nend\nfunction R.assign(a,b,v)\n    if a==b then return a end\n    R.clear(a)\n    if numeric(b) then return R.resize(a,b,v) end\n    return R.extend(a,b)\nend\nfunction R.slice(a,i,j)\n    if type(a)=='string' then\n        local n=#a\n        i=index(i or 0); j=index(j or n)\n        assert(j<=n,'string slice out of bounds')\n        assert(j>=i,'reversed string slice range')\n        return a:sub(i+1,j)\n    end\n    local out=R.list()\n    for p=bound(a,i or 0)+1,bound(a,j or #a) do out[#out+1]=a[p] end\n    return out\nend\nfunction R.swap(a,i,j)\n    if j==nil then\n        local tmp=R.collect(a)\n        R.assign(a,i); R.assign(i,tmp)\n    else\n        local x,y=R.at(a,i),R.at(a,j)\n        R.set(a,i,y); R.set(a,j,x)\n    end\n    return a\nend\nfunction R.reverse(a)\n    for i=1,math.floor(#a/2) do local j=#a-i+1; a[i],a[j]=a[j],a[i] end\n    return a\nend\nfunction R.sort(a,f)\n    if f then table.sort(a,function(x,y) return f(x,y) end) else table.sort(a,less) end\n    return a\nend\nfunction R.sorted(o,f) return R.sort(R.collect(o),f) end\nfunction R.find_if(o,f)\n    local i=0\n    for x in R.iter(o) do if f(x) then return i end; i=i+1 end\n    return -1\nend\nfunction R.find(o,v) return R.find_if(o,function(x) return R.eq(x,v) end) end\nfunction R.contains(o,v)\n    if type(o)=='string' then return type(v)=='string' and o:find(v,1,true)~=nil end\n    if type(o)=='table' and o.entries then return o.entries[key(v)]~=nil end\n    return R.find(o,v)~=-1\nend\nfunction R.count(o,v)\n    local n=0\n    for x in R.iter(o) do if R.eq(x,v) then n=n+1 end end\n    return n\nend\n\n-- FIFO queues with constant-time removal of losing select cases.\nlocal function push(q,node)\n    node.prev,node.owner=q.last,q\n    if q.last then q.last.next=node else q.first=node end\n    q.last=node\nend\nlocal function unlink(node)\n    local q=node.owner\n    if node.prev then node.prev.next=node.next else q.first=node.next end\n    if node.next then node.next.prev=node.prev else q.last=node.prev end\n    node.prev,node.next,node.owner=nil,nil,nil\nend\nlocal function cancel(w)\n    for _,node in ipairs(w) do unlink(node) end\nend\nlocal function register(w,q,i,v)\n    local node={waiter=w,i=i,value=v}\n    w[#w+1]=node\n    push(q,node)\nend\nlocal function wake(node,value,err)\n    local w=node.waiter\n    cancel(w)\n    w.i,w.value,w.err=node.i,value,err\n    if w.task then push(tasks,w.task) end\nend\nlocal function tick()\n    local t=tasks.first\n    unlink(t)\n    current=t\n    local result=pack(coroutine.resume(t.co))\n    current=nil\n    if coroutine.status(t.co)=='dead' then\n        t.result=result\n        while t.joiners.first do wake(t.joiners.first) end\n    elseif not t.wait then push(tasks,t) end\nend\nlocal function park(w)\n    if current then\n        -- Generator frames forward this suspension to the task coroutine.\n        current.wait=w\n        coroutine.yield()\n        current.wait=nil\n    else\n        while not w.i do\n            if not tasks.first then\n                cancel(w)\n                error('cooperative scheduler deadlock')\n            end\n            tick()\n        end\n    end\n    if w.err then error(w.err,0) end\n    return w.i,w.value\nend\nfunction R.spawn(fn,...)\n    local args=pack(...)\n    args.fn=fn\n    local t={kind='Task',joiners={},co=coroutine.create(function() return args.fn(unpack(args,1,args.n)) end)}\n    push(tasks,t)\n    return t\nend\nfunction R.join(t)\n    if not t.result then\n        local w={task=current}\n        register(w,t.joiners,1)\n        park(w)\n    end\n    local r=t.result\n    if not r[1] then error(r[2],0) end\n    return unpack(r,2,r.n)\nend\nfunction R.yield(...)\n    local co,main=coroutine.running()\n    if co and not main then return coroutine.yield(...) end\n    if tasks.first then tick() end\nend\nfunction R.channel(cap)\n    return {kind='Channel',limit=cap and index(cap) or math.huge,head=1,tail=0,queue={},send={},recv={}}\nend\nfunction R.chan(n) return R.channel(n or 0) end\nlocal function buffer(c,v)\n    c.tail=c.tail+1\n    c.queue[c.tail]=v\nend\nlocal function trySend(c,v)\n    assert(not c.closed,'closed channel')\n    if c.recv.first then wake(c.recv.first,v)\n    elseif c.tail-c.head+1<c.limit then buffer(c,v)\n    else return false end\n    return true\nend\nlocal function tryRecv(c)\n    local sender=c.send.first\n    if c.head<=c.tail then\n        local v=c.queue[c.head]\n        c.queue[c.head],c.head=nil,c.head+1\n        -- Reserve the freed slot before another sender can overtake this one.\n        if sender then buffer(c,sender.value); wake(sender) end\n        return true,v\n    end\n    if sender then wake(sender); return true,sender.value end\n    return c.closed,nil\nend\nfunction R.send(c,v)\n    assert(v~=nil,'cannot send nil')\n    if not trySend(c,v) then\n        local w={task=current}\n        register(w,c.send,1,v)\n        park(w)\n    end\nend\nfunction R.recv(c)\n    local ok,v=tryRecv(c)\n    if ok then return v end\n    local w={task=current}\n    register(w,c.recv,1)\n    local _,value=park(w)\n    return value\nend\nR.receive=R.recv\nfunction R.select(cases,hasDefault)\n    for _,case in ipairs(cases) do\n        assert(case[1]=='recv' or case[1]=='send','invalid select operation')\n        assert(case[2].kind=='Channel','expected channel')\n        assert(case[1]~='send' or case[3]~=nil,'cannot send nil')\n    end\n    -- Probe before registering so a select cannot rendezvous with itself.\n    for i,case in ipairs(cases) do\n        if case[1]=='recv' then\n            local ok,v=tryRecv(case[2])\n            if ok then return i,v end\n        elseif trySend(case[2],case[3]) then return i,nil end\n    end\n    if hasDefault then return 0,nil end\n    local w={task=current}\n    for i,case in ipairs(cases) do register(w,case[2][case[1]],i,case[3]) end\n    return park(w)\nend\nfunction R.close(c)\n    c.closed=true\n    while c.recv.first do wake(c.recv.first) end\n    while c.send.first do wake(c.send.first,nil,'closed channel') end\nend\n\nlocal ffi\nlocal function native()\n    if not ffi then\n        local ok,mod=pcall(require,'ffi')\n        assert(ok,'C interop requires LuaJIT ffi')\n        ffi=mod\n    end\n    return ffi\nend\nfunction R.cdef(decl) return native().cdef(decl) end\nfunction R.loadlib(name) return native().load(name) end\nfunction R.cstr(ptr) return native().string(ptr) end\n-- FFI returns 64-bit integers as cdata. Convert them to Simp numbers.\nfunction R.cvalue(v)\n    if type(v)~='cdata' then return v end\n    local s=tostring(v)\n    local digits=s:match('^(-?%d+)LL$') or s:match('^(-?%d+)ULL$')\n    if digits then return R.num(digits) end\n    return v\nend\n-- C takes machine numbers: convert arbitrary-precision values at the boundary.\nlocal function cplain(v)\n    if type(v)=='table' and R.numeric(v) then return tonumber(R.numberKey(v)) end\n    return v\nend\nfunction R.cargs(...)\n    local n=select('#',...)\n    local a={}\n    for i=1,n do a[i]=cplain((select(i,...))) end\n    return unpack(a,1,n)\nend\nR.C=setmetatable({}, {\n    __index=function(_,name) return function(...) return R.cvalue(native().C[name](R.cargs(...))) end end,\n    __call=function(_,name,...) return R.cvalue(native().C[name](R.cargs(...))) end\n})\nend\n\n-- Embedded after local R = {}. Magnitudes are unsigned decimal strings;\n-- scale counts fractional places. Keep native results short enough that\n-- LuaJIT's default tostring never rounds them or switches to exponent form.\ndo\n    local mt = {}\n    local function trim(s)\n        local i = s:find('[^0]')\n        return i and s:sub(i) or '0'\n    end\n\n    local function pad(s, n)\n        if s == '0' or n == 0 then return s end\n        return s .. string.rep('0', n)\n    end\n\n    local function make(sign, digits, scale)\n        digits = trim(digits)\n        if digits == '0' then return 0 end\n        if scale < 0 then\n            digits, scale = pad(digits, -scale), 0\n        elseif scale > 0 then\n            local last = #digits\n            while scale > 0 and digits:byte(last) == 48 do\n                last, scale = last - 1, scale - 1\n            end\n            digits = digits:sub(1, last)\n        end\n        if scale == 0 and #digits <= 14 then return sign * tonumber(digits) end\n        return setmetatable({sign = sign, digits = digits, scale = scale}, mt)\n    end\n\n    function R.num(s)\n        if type(s) ~= 'string' then error('expected numeric string') end\n        local body, exp = s:match('^([+-]?[%d.]+)[eE]([+-]?%d+)$')\n        local prefix, whole, frac = (body or s):match('^([+-]?)(%d*)%.?(%d*)$')\n        if not prefix or whole .. frac == '' then error('invalid number: ' .. s) end\n        exp = tonumber(exp or '0')\n        if exp < -1000000 or exp > 1000000 then error('decimal exponent out of range') end\n        return make(prefix == '-' and -1 or 1, whole .. frac, #frac - exp)\n    end\n\n    function R.numeric(v)\n        if type(v) == 'number' then return v > -math.huge and v < math.huge end\n        return type(v) == 'table' and getmetatable(v) == mt\n    end\n\n    local function parts(v)\n        if not R.numeric(v) then error('expected finite number') end\n        if type(v) == 'table' then return v.sign, v.digits, v.scale end\n        if v == 0 then return 1, '0', 0 end\n        if v % 1 ~= 0 then return parts(R.num(tostring(v))) end\n        local s = math.type and math.type(v) == 'integer' and tostring(v) or string.format('%.0f', v)\n        if v < 0 then return -1, s:sub(2), 0 end\n        return 1, s, 0\n    end\n\n    function R.numberKey(v)\n        local sign, d, k = parts(v)\n        if k >= #d then\n            d = '0.' .. string.rep('0', k - #d) .. d\n        elseif k > 0 then\n            d = d:sub(1, #d-k) .. '.' .. d:sub(#d-k+1)\n        end\n        return (sign < 0 and '-' or '') .. d\n    end\n\n    local function cmp(a, b)\n        if #a ~= #b then return #a < #b and -1 or 1 end\n        if a == b then return 0 end\n        return a < b and -1 or 1\n    end\n\n    local function align(a, i, b, j)\n        local k = math.max(i, j)\n        return pad(a, k-i), pad(b, k-j), k\n    end\n\n    function R.compare(x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if s ~= t then return s end\n        return s * cmp(align(a, i, b, j))\n    end\n\n    function R.neg(x)\n        local s, a, i = parts(x)\n        return make(-s, a, i)\n    end\n\n    -- Compute a + direction*b, with a >= b for subtraction.\n    local function combine(a, b, direction)\n        local out, carry = {}, 0\n        local n = math.max(#a, #b)\n        for p = 0, n-1 do\n            local x = p < #a and a:byte(#a-p)-48 or 0\n            local y = p < #b and b:byte(#b-p)-48 or 0\n            local z = x + direction*y + carry\n            out[n-p+1] = string.char(48 + z%10)\n            carry = math.floor(z/10)\n        end\n        out[1] = carry == 1 and '1' or ''\n        return trim(table.concat(out))\n    end\n\n    -- Base 10^6 keeps each multiply-accumulate below 2^53 on LuaJIT.\n    local function chunks(d)\n        local v = {}\n        for i = #d, 1, -6 do v[#v+1] = tonumber(d:sub(math.max(1, i-5), i)) end\n        return v\n    end\n\n    local function mul(a, b)\n        if a == '0' or b == '0' then return '0' end\n        local x, y, out = chunks(a), chunks(b), {}\n        for i = 1, #x do\n            local carry = 0\n            for j = 1, #y do\n                local p = i+j-1\n                local z = x[i]*y[j] + (out[p] or 0) + carry\n                out[p], carry = z%1000000, math.floor(z/1000000)\n            end\n            out[i+#y] = carry\n        end\n        local text = {}\n        for i = #out, 1, -1 do text[#text+1] = string.format('%06d', out[i]) end\n        return trim(table.concat(text))\n    end\n\n    local function divide(a, b, fractional)\n        if b == '0' then error('division by zero') end\n        local multiples = {[0] = '0', b}\n        for n = 2, 9 do multiples[n] = combine(multiples[n-1], b, 1) end\n        local rem, out = '0', {}\n        local function step(d)\n            rem = trim(rem .. d)\n            local n = 9\n            while cmp(rem, multiples[n]) < 0 do n = n-1 end\n            if n > 0 then rem = combine(rem, multiples[n], -1) end\n            out[#out+1] = string.char(48+n)\n        end\n        for p = 1, #a do step(a:sub(p,p)) end\n        local q = trim(table.concat(out))\n        if not fractional or rem == '0' then return q, rem, 0 end\n\n        -- A terminating reduced denominator divides 10^k for k <= log2(b).\n        -- Continue far enough to distinguish it from a repeating quotient.\n        local limit = math.max(4*#b, #b+34)\n        out = {}\n        while rem ~= '0' and #out < limit do step('0') end\n        local frac = table.concat(out)\n        if rem ~= '0' then\n            if #q > 34 then return pad(q:sub(1,34), #q-34), rem, 0 end\n            local places = q == '0' and frac:find('[^0]')+33 or 34-#q\n            frac = frac:sub(1, places)\n        end\n        return q .. frac, rem, #frac\n    end\n\n    local function power(x, sign, exponent, scale)\n        if scale ~= 0 then error('expected integer exponent') end\n        if exponent == '0' then return 1 end\n        if R.compare(x, 0) == 0 then\n            if sign < 0 then error('division by zero') end\n            return 0\n        end\n        if R.compare(x, 1) == 0 then return 1 end\n        if R.compare(x, -1) == 0 then return exponent:byte(-1)%2 == 0 and 1 or -1 end\n        local n = tonumber(exponent)\n        if n > 9007199254740991 then error('power exponent out of range') end\n        local result = 1\n        while n > 0 do\n            if n%2 == 1 then result = R.arith('*', result, x) end\n            n = math.floor(n/2)\n            if n > 0 then x = R.arith('*', x, x) end\n        end\n        if sign < 0 then return R.arith('/', 1, result) end\n        return result\n    end\n\n    function R.arith(op, x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if op == '*' then return make(s*t, mul(a,b), i+j) end\n        if op == '^' or op == '**' then return power(x, t, b, j) end\n        local k\n        a, b, k = align(a, i, b, j)\n        if op == '+' or op == '-' then\n            if op == '-' then t = -t end\n            if s == t then return make(s, combine(a,b,1), k) end\n            if cmp(a,b) < 0 then return make(t, combine(b,a,-1), k) end\n            return make(s, combine(a,b,-1), k)\n        end\n        if op == '/' or op == '//' or op == '%' then\n            local q, r, places = divide(a, b, op == '/')\n            if op == '/' then return make(s*t, q, places) end\n            if s ~= t and r ~= '0' then\n                q, r = combine(q,'1',1), combine(b,r,-1)\n            end\n            if op == '%' then return make(t, r, k) end\n            return make(s*t, q, 0)\n        end\n        error('unknown arithmetic operator: ' .. tostring(op))\n    end\n\n    function R.abs(x)\n        if R.compare(x,0) < 0 then return R.neg(x) end\n        return x\n    end\n    function R.min(x,y)\n        if R.compare(x,y) <= 0 then return x end\n        return y\n    end\n    function R.max(x,y)\n        if R.compare(x,y) >= 0 then return x end\n        return y\n    end\n    function R.clamp(x,lo,hi)\n        assert(R.compare(lo,hi) <= 0,'clamp bounds reversed')\n        if R.compare(x,lo) < 0 then return lo end\n        if R.compare(x,hi) > 0 then return hi end\n        return x\n    end\n    function R.floor(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s < 0 and -1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s < 0 and frac:find('[^0]') then return R.arith('-',v,1) end\n        return v\n    end\n    function R.ceil(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s > 0 and 1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s > 0 and frac:find('[^0]') then return R.arith('+',v,1) end\n        return v\n    end\n    function R.round(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        local whole = #a > k and a:sub(1,#a-k) or '0'\n        local frac = #a > k and a:sub(#a-k+1) or string.rep('0',k-#a)..a\n        local v = make(1,whole,0)\n        if frac:byte(1) >= 53 then v = R.arith('+',v,1) end\n        if s < 0 then return R.neg(v) end\n        return v\n    end\n    function R.gcd(a,b)\n        local _,_,ka = parts(a); local _,_,kb = parts(b)\n        assert(ka == 0 and kb == 0,'gcd expects integers')\n        local x,y = R.abs(a),R.abs(b)\n        while R.compare(y,0) ~= 0 do\n            local r = R.arith('%',x,y)\n            x,y = y,R.abs(r)\n        end\n        return x\n    end\n    function R.divmod(a,b)\n        return R.tuple(R.arith('//',a,b), R.arith('%',a,b))\n    end\n    function R.sqrt(x)\n        if R.compare(x,0) < 0 then error('sqrt of negative number') end\n        if R.compare(x,0) == 0 then return 0 end\n        local approx = tonumber(R.numberKey(x))\n        if not approx or approx == math.huge then error('number out of range for sqrt') end\n        local y = R.num(string.format('%.17g',math.sqrt(approx)))\n        for _=1,8 do y = R.arith('/',R.arith('+',y,R.arith('/',x,y)),2) end\n        return y\n    end\n    function R.pow(x,y) return R.arith('^',x,y) end\n    function R.parse_int(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?%d+$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.parse_decimal(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?[%d%.]+[eE]?[+-]?%d*$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.random() return math.random() end\n    function R.random_int(lo,hi)\n        local a,b = tonumber(R.numberKey(lo)),tonumber(R.numberKey(hi))\n        assert(a and b and a <= b,'invalid random range')\n        return math.random(a,b)\n    end\n    function R.random_seed(seed)\n        math.randomseed(tonumber(R.numberKey(seed)))\n        return R.None\n    end\n\n    mt.__tostring, mt.__unm = R.numberKey, R.neg\n    mt.__eq = function(a,b) return R.compare(a,b) == 0 end\n    mt.__lt = function(a,b) return R.compare(a,b) < 0 end\n    mt.__le = function(a,b) return R.compare(a,b) <= 0 end\n    for name, op in pairs({__add='+', __sub='-', __mul='*', __div='/', __idiv='//', __mod='%', __pow='^'}) do\n        mt[name] = function(a,b) return R.arith(op,a,b) end\n    end\nend\n\ndo\nlocal unpack = table.unpack or unpack\nlocal spread, kw, named = {}, {}, {}\nfunction R.spread(list) return setmetatable({list}, spread) end\nfunction R.kw(map) return setmetatable({map}, kw) end\nfunction R.named(name,value) return setmetatable({name,value}, named) end\n\nfunction R.args(...)\n    local a,k = R.list(), R.map('',{})\n    local function keyword(name,value)\n        assert(type(name)=='string', 'expected string keyword')\n        assert(R.get(k,name)==nil, 'duplicate keyword: '..name)\n        R.set(k,name,value)\n    end\n    for i=1,select('#',...) do\n        local v = select(i,...)\n        local marker = getmetatable(v)\n        if marker==spread then\n            assert(R.is(v[1],'List') or R.is(v[1],'Tuple'), 'expected list to spread')\n            for _,x in ipairs(v[1]) do a[#a+1]=x end\n        elseif marker==kw then\n            assert(type(v[1])=='table' and v[1].entries, 'expected keyword map')\n            for _,e in ipairs(v[1].order) do keyword(e.key,e.value) end\n        elseif marker==named then\n            keyword(v[1],v[2])\n        else\n            assert(v~=nil, 'use None instead of nil')\n            a[#a+1]=v\n        end\n    end\n    return a,k\nend\n\n-- Keep keywords marked so forwarding through a vararg wrapper is lossless.\nfunction R.call(fn,...)\n    for i=1,select('#',...) do\n        local marker = getmetatable((select(i,...)))\n        if marker==spread or marker==kw or marker==named then\n            local a,k = R.args(...)\n            if #k.order>0 then a[#a+1]=R.kw(k) end\n            return fn(unpack(a))\n        end\n    end\n    return fn(...)\nend\n\nlocal callable = {__call=function(self,...) return R.call(self.fn,...) end}\nlocal nameKey,docKey,wrappedKey = R.atom('name'),R.atom('doc'),R.atom('wrapped')\nfunction R.fn(name,fn,doc)\n    return setmetatable({kind='Fn',fn=R.catch(fn),[nameKey]=name,[docKey]=doc or R.None,[wrappedKey]=R.None}, callable)\nend\nR.FunTools = {__module=true}\nfunction R.FunTools.wraps(original)\n    return function(wrapper)\n        if type(wrapper)=='function' then wrapper=R.fn(original[nameKey],wrapper) end\n        wrapper[nameKey],wrapper[docKey],wrapper[wrappedKey] = original[nameKey],original[docKey],original\n        return wrapper\n    end\nend\nfunction R.field(v,name)\n    if v.__module then\n        assert(v[name]~=nil,'unknown field: '..name)\n        return v[name]\n    end\n    return R.get(v,R.atom(name))\nend\nfunction R.dot(receiver,name,fallback,...)\n    if receiver==R.C then return R.call(R.C[name],...) end\n    if type(receiver)=='table' and receiver.__module then\n        assert(name:sub(1,1)~='_', 'private module field: '..name)\n        local field = R.get(receiver,name)\n        assert(field~=nil, 'unknown module field: '..name)\n        return R.call(field,...)\n    end\n    if type(receiver)=='table' and (receiver.entries or receiver.kind=='Fn') then\n        local field=R.get(receiver,R.atom(name))\n        if field~=nil then return R.call(field,...) end\n    end\n    return R.call(fallback,receiver,...)\nend\n\nlocal function kind(v)\n    if R.numeric(v) then return 'Num' end\n    local t = type(v)\n    if t=='table' then return rawget(v,'kind') or t end\n    if t=='string' then return 'Str' end\n    if t=='boolean' then return 'Bool' end\n    if t=='function' then return 'Fn' end\n    return t\nend\n\n-- Split only outside nested generic arguments.\nlocal function split(s,sep)\n    local parts,start,depth = {},1,0\n    for i=1,#s do\n        local c=s:sub(i,i)\n        if c=='[' or c=='<' or c=='{' then depth=depth+1\n        elseif c==']' or c=='>' or c=='}' then depth=depth-1\n        elseif depth==0 and c==sep then\n            parts[#parts+1]=s:sub(start,i-1)\n            start=i+1\n        end\n    end\n    parts[#parts+1]=s:sub(start)\n    return parts\nend\nlocal function isChar(v)\n    return type(v)=='string' and v:match('^[%z\\1-\\127\\194-\\244][\\128-\\191]*$')~=nil\nend\nlocal function dynamicType(v)\n    local t=kind(v)\n    if t=='Num' then return R.numberKey(v):find('%.') and 'Decimal' or 'Int' end\n    if t=='Str' and isChar(v) then return 'Char' end\n    return t\nend\nlocal function matches(v,s,G)\n    local union=split(s,'|')\n    if #union>1 then\n        -- Only commit bindings from a successful alternative.\n        for _,alt in ipairs(union) do\n            local trial=setmetatable({}, {__index=G})\n            if matches(v,alt,trial) then\n                for name,t in pairs(trial) do G[name]=t end\n                return true\n            end\n        end\n        return false\n    end\n    local record,keys=s:match('^([%w_]+)%%{(.*)}$')\n    if record then\n        if kind(v)~=record or type(v)~='table' or not v.entries then return false end\n        local required,extras={},{}\n        for k in keys:gmatch('[^,]+') do\n            local prefix=k:sub(1,1)\n            if prefix==\"'\" then extras[#extras+1]=k\n            else\n                local key\n                if prefix=='@' then key=R.atom(k:sub(2))\n                else key=k:sub(2):gsub('..',function(pair) return string.char(tonumber(pair,16)) end) end\n                if R.get(v,key)==nil then return false end\n                required[key]=true\n            end\n        end\n        if #extras==0 then return true end\n        local function accepts(extra,t)\n            local g=G[extra]\n            if g==nil then return true end\n            if type(g)=='string' then return g==t end\n            if type(g)=='table' then return g[t]==true end\n            return false\n        end\n        local function repr(key)\n            if type(key)=='string' then return 's'..key end\n            if R.numeric(key) then return 'n'..R.numberKey(key) end\n            if type(key)=='table' and key.kind=='Atom' then return 'a'..key.name end\n            return type(key)..R.str(key)\n        end\n        local available={}\n        for _,e in ipairs(v.order) do\n            if not required[e.key] then\n                available[#available+1]={key=e.key,type=dynamicType(e.key)}\n            end\n        end\n        table.sort(available,function(a,b)\n            if a.type~=b.type then return a.type<b.type end\n            return repr(a.key)<repr(b.key)\n        end)\n        local assignment,used,results={},{},{}\n        local found=false\n        local function search(pos)\n            if pos>#extras then\n                found=true\n                for i,extra in ipairs(extras) do\n                    local set=results[extra]\n                    if not set then set={}; results[extra]=set end\n                    set[assignment[i]]=true\n                end\n                return\n            end\n            local extra=extras[pos]\n            for idx,cand in ipairs(available) do\n                if not used[idx] and accepts(extra,cand.type) then\n                    used[idx]=true\n                    assignment[pos]=cand.type\n                    search(pos+1)\n                    used[idx]=false\n                    assignment[pos]=nil\n                end\n            end\n        end\n        search(1)\n        if not found then return false end\n        for extra,set in pairs(results) do G[extra]=set end\n        return true\n    end\n    local base,args=s:match('^([%w_]+)%[(.*)%]$')\n    if not base then base,args=s:match('^([%w_]+)<(.*)>$') end\n    if not base then base,args=s:match(\"^([%w_]+)('[%w_]+)$\") end\n    base=base or s\n    if base=='Any' then return true end\n    if base:sub(1,1)==\"'\" then\n        local t=dynamicType(v)\n        if type(G[base])=='table' then\n            if not G[base][t] then return false end\n            G[base]=t\n            return true\n        end\n        if G[base] then return G[base]==t end\n        G[base]=t\n        return true\n    end\n    if base=='Option' then return v==R.None or (R.is(v,'Some',1) and (not args or matches(v[1],args,G))) end\n    if base=='Result' then return R.is(v,'Ok',1) or R.is(v,'Err',1) end\n    if base=='Decimal' then return R.numeric(v) end\n    if base=='Char' then return isChar(v) end\n    if base=='Number' then return R.numeric(v) end\n    if base=='Int' then return R.numeric(v) and not R.numberKey(v):find('%.') end\n    if kind(v)~=base then return false end\n    if not args then return true end\n    local types=split(args,',')\n    if base=='List' then\n        if #types~=1 then return false end\n        for _,x in ipairs(v) do if not matches(x,types[1],G) then return false end end\n    elseif base=='Map' then\n        if #types~=2 then return false end\n        for _,e in ipairs(v.order) do\n            if not matches(e.key,types[1],G) or not matches(e.value,types[2],G) then return false end\n        end\n    elseif base=='Tuple' then\n        if #types~=#v then return false end\n        for i,t in ipairs(types) do if not matches(v[i],t,G) then return false end end\n    end\n    return true\nend\nfunction R.typed(value,s,G,label)\n    assert(matches(value,(s:gsub('%s+','')),G or {}), 'expected '..(label or s)..', got '..kind(value))\n    return value\nend\nR.listAssign = R.assign\nfunction R.assign(old,new)\n    assert(kind(old)==kind(new), 'cannot assign '..kind(new)..' to '..kind(old))\n    return new\nend\n\nR.ops = {}\nlocal active = setmetatable({}, {__mode='k'})\nfunction R.bin(op,a,b)\n    local fn=R.ops[op]\n    if fn then\n        -- Re-entering the same operator from its overload uses the built-in.\n        local thread=coroutine.running() or R\n        local busy=active[thread] or {}\n        if not busy[op] then\n            active[thread],busy[op]=busy,true\n            local ok,result=pcall(R.call,fn,a,b)\n            busy[op]=nil\n            if not ok then error(result,0) end\n            return result\n        end\n    end\n    if op=='in' then return R.contains(b,a) end\n        if op=='is' then return rawequal(a,b) end\n        if op=='==' then return R.eq(a,b) end\n    if op=='!=' or op=='~=' then return not R.eq(a,b) end\n    local cmp\n    if R.numeric(a) and R.numeric(b) then\n        if op~='<' and op~='>' and op~='<=' and op~='>=' then return R.arith(op,a,b) end\n        cmp=R.compare(a,b)\n    elseif type(a)=='string' and type(b)=='string' then\n        if op=='+' or op=='..' then return a..b end\n        if op=='/' then\n            if a=='' then return b end\n            return (a:gsub('/+$',''))..'/'..(b:gsub('^/+',''))\n        end\n        cmp=a==b and 0 or (a<b and -1 or 1)\n    end\n    if cmp then\n        if op=='<' then return cmp<0 end\n        if op=='>' then return cmp>0 end\n        if op=='<=' then return cmp<=0 end\n        if op=='>=' then return cmp>=0 end\n    end\n    error('unsupported operator: '..kind(a)..' '..op..' '..kind(b))\nend\n\n-- ",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"?"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," raises an unwind marker that R.catch turns into an early return from\n-- the innermost R.fn call. This keeps ? usable inside short-circuit\n-- expressions, arguments, closures and if-expressions.\nlocal unwind = {}\nfunction R.propagate(v)\n    if R.is(v,'Err') or v==R.None then\n        error({[unwind]=true,value=v},0)\n    end\n    assert(R.is(v,'Ok',1) or R.is(v,'Some',1),'expected Result or Option')\n    return v[1]\nend\nfunction R.catch(fn)\n    return function(...)\n        local ok,value=pcall(fn,...)\n        if ok then return value end\n        if type(value)=='table' and value[unwind] then return value.value end\n        error(value,0)\n    end\nend\nend\n\n-- Higher-level pure Lua standard library used by the implicit Prelude.\ndo\nlocal task_join = R.join\nlocal function kind(v) return type(v)=='table' and v.kind or nil end\nlocal function is_some(v) return R.is(v,'Some',1) end\nlocal function is_ok(v) return R.is(v,'Ok',1) end\nlocal function is_err(v) return R.is(v,'Err',1) end\nlocal function present(v) return is_some(v) or is_ok(v) end\nlocal function message(v)\n    if type(v)=='string' then return v end\n    return R.str(v)\nend\nlocal function order(a,b)\n    if R.numeric(a) and R.numeric(b) then return R.compare(a,b) end\n    if a < b then return -1 end\n    if a > b then return 1 end\n    return 0\nend\nlocal function utf8chars(s)\n    local out = {}\n    local i,n = 1,#s\n    while i <= n do\n        local b = s:byte(i)\n        local width = 1\n        if b >= 240 then width = 4 elseif b >= 224 then width = 3 elseif b >= 192 then width = 2 end\n        if i + width - 1 > n then width = 1 end\n        out[#out+1] = s:sub(i,i+width-1)\n        i = i + width\n    end\n    return out\nend\n\n-- ---- strings ----\nfunction R.split(text, separator)\n    assert(type(text)=='string' and type(separator)=='string','split expects strings')\n    local out = R.list()\n    if separator == '' then\n        out = utf8chars(text)\n        return out\n    end\n    local pos = 1\n    while true do\n        local first,last = text:find(separator,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        pos = last + 1\n    end\n    return out\nend\nfunction R.join(items, separator)\n    if separator == nil then return task_join(items) end\n    assert(type(separator)=='string','join separator must be a string')\n    local parts = {}\n    local i = 0\n    for value in R.iter(items) do\n        i = i + 1\n        parts[i] = type(value)=='string' and value or R.str(value)\n    end\n    return table.concat(parts,separator)\nend\nfunction R.lower(text)\n    assert(type(text)=='string','lower expects a string')\n    return string.lower(text)\nend\nfunction R.upper(text)\n    assert(type(text)=='string','upper expects a string')\n    return string.upper(text)\nend\nfunction R.trim(text)\n    assert(type(text)=='string','trim expects a string')\n    return (text:gsub('^%s+',''):gsub('%s+$',''))\nend\nfunction R.trim_start(text)\n    assert(type(text)=='string','trim_start expects a string')\n    return (text:gsub('^%s+',''))\nend\nfunction R.trim_end(text)\n    assert(type(text)=='string','trim_end expects a string')\n    return (text:gsub('%s+$',''))\nend\nfunction R.starts_with(text,prefix)\n    assert(type(text)=='string' and type(prefix)=='string','starts_with expects strings')\n    return text:sub(1,#prefix) == prefix\nend\nfunction R.ends_with(text,suffix)\n    assert(type(text)=='string' and type(suffix)=='string','ends_with expects strings')\n    return suffix == '' or text:sub(#text-#suffix+1) == suffix\nend\nfunction R.replace(text,old,new)\n    assert(type(text)=='string' and type(old)=='string' and type(new)=='string','replace expects strings')\n    if old == '' then return text end\n    local out,pos = {},1\n    while true do\n        local first,last = text:find(old,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        out[#out+1] = new\n        pos = last + 1\n    end\n    return table.concat(out)\nend\nfunction R.utf8_len(text)\n    assert(type(text)=='string','utf8_len expects a string')\n    return #utf8chars(text)\nend\nfunction R.utf8_chars(text)\n    assert(type(text)=='string','utf8_chars expects a string')\n    local out = R.list()\n    for _,ch in ipairs(utf8chars(text)) do out[#out+1] = ch end\n    return out\nend\nfunction R.utf8_slice(text,first,last)\n    assert(type(text)=='string','utf8_slice expects a string')\n    local chars = utf8chars(text)\n    local i = first and tonumber(R.numberKey(first)) or 0\n    local j = last and tonumber(R.numberKey(last)) or #chars\n    assert(i >= 0 and j >= i and j <= #chars,'utf8_slice out of bounds')\n    local out = {}\n    for p=i+1,j do out[#out+1] = chars[p] end\n    return table.concat(out)\nend\n\n-- ---- Option and Result ----\nfunction R.is_some(v) return is_some(v) end\nfunction R.is_none(v) return v == R.None end\nfunction R.is_ok(v) return is_ok(v) end\nfunction R.is_err(v) return is_err(v) end\nfunction R.ok(v)\n    if is_ok(v) then return R.Some(v[1]) end\n    if is_err(v) then return R.None end\n    if v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.err(v)\n    if is_err(v) then return R.Some(v[1]) end\n    if is_ok(v) then return R.None end\n    error('expected Result')\nend\nfunction R.unwrap(v)\n    if present(v) then return v[1] end\n    if v == R.None then error('called unwrap on None') end\n    if is_err(v) then error('called unwrap on Err: '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.unwrap_err(v)\n    if is_err(v) then return v[1] end\n    if is_ok(v) then error('called unwrap_err on Ok: '..R.str(v[1])) end\n    error('expected Result')\nend\nfunction R.expect(v,text)\n    if present(v) then return v[1] end\n    local msg = message(text)\n    if v == R.None then error(msg..': None') end\n    if is_err(v) then error(msg..': '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.expect_err(v,text)\n    if is_err(v) then return v[1] end\n    local msg = message(text)\n    if is_ok(v) then error(msg..': Ok('..R.str(v[1])..')') end\n    error('expected Result')\nend\nfunction R.unwrap_or(v,fallback)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.unwrap_or_else(v,fn)\n    if present(v) then return v[1] end\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.map_err(v,fn)\n    if is_err(v) then return R.Err(fn(v[1])) end\n    if is_ok(v) or v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.and_then(v,fn)\n    if v == R.None or is_err(v) then return v end\n    if present(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.or_else(v,fn)\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    if present(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.option_or(v,fallback)\n    if present(v) then return v end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.ok_or(v,err)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(err) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.ok_or_else(v,fn)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(fn()) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.is_some_and(v,predicate)\n    if not is_some(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.is_ok_and(v,predicate)\n    if not is_ok(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.inspect(v,fn)\n    if present(v) then fn(v[1]) end\n    return v\nend\nfunction R.map_or(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.map_or_else(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None then return fallback() end\n    if is_err(v) then return fallback(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.flatten(v)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return v end\n    error('expected Option or Result')\nend\n\n-- ---- collections ----\nfunction R.flat_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        for nested in R.iter(fn(value)) do out[#out+1] = nested end\n    end\n    return out\nend\nfunction R.filter_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        local mapped = fn(value)\n        if is_some(mapped) then out[#out+1] = mapped[1] end\n    end\n    return out\nend\nfunction R.partition(items,predicate)\n    local yes,no = R.list(),R.list()\n    for value in R.iter(items) do\n        if predicate(value) then yes[#yes+1] = value else no[#no+1] = value end\n    end\n    return R.tuple(yes,no)\nend\nfunction R.group_by(items,keyfn)\n    local out = R.map('',{})\n    for value in R.iter(items) do\n        local key = keyfn(value)\n        local bucket = R.get(out,key)\n        if bucket == nil then bucket = R.list(); R.set(out,key,bucket) end\n        bucket[#bucket+1] = value\n    end\n    return out\nend\nfunction R.unique(items)\n    local out = R.list()\n    for value in R.iter(items) do\n        local exists = false\n        for _,seen in ipairs(out) do if R.eq(seen,value) then exists = true; break end end\n        if not exists then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.take(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'take count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then break end\n        out[#out+1] = value; i = i + 1\n    end\n    return out\nend\nfunction R.skip(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'skip count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then out[#out+1] = value end\n        i = i + 1\n    end\n    return out\nend\nfunction R.take_while(items,predicate)\n    local out = R.list()\n    for value in R.iter(items) do\n        if not predicate(value) then break end\n        out[#out+1] = value\n    end\n    return out\nend\nfunction R.skip_while(items,predicate)\n    local out, keeping = R.list(),false\n    for value in R.iter(items) do\n        if not keeping and not predicate(value) then keeping = true end\n        if keeping then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.min_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) < 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.max_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) > 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.sort_by(items,keyfn)\n    local out = R.collect(items)\n    local keyed = {}\n    for i,value in ipairs(out) do keyed[i] = {value=value, key=keyfn(value), index=i} end\n    table.sort(keyed,function(a,b)\n        local c = order(a.key,b.key)\n        if c ~= 0 then return c < 0 end\n        return a.index < b.index\n    end)\n    for i,item in ipairs(keyed) do out[i] = item.value end\n    return out\nend\nfunction R.index_of(items,value) return R.find(items,value) end\nfunction R.sum_by(items,fn)\n    local sum = 0\n    for value in R.iter(items) do sum = R.arith('+',sum,fn(value)) end\n    return sum\nend\n\n-- ---- maps ----\nfunction R.entries(m)\n    assert(type(m)=='table' and m.entries,'entries expects a Map')\n    local out = R.list()\n    for tuple in R.iter(m) do out[#out+1] = tuple end\n    return out\nend\nfunction R.has_key(m,key)\n    assert(type(m)=='table' and m.entries,'has_key expects a Map')\n    return R.get(m,key) ~= nil\nend\nfunction R.get_or(m,key,fallback)\n    local value = R.get(m,key)\n    if value == nil then return fallback end\n    return value\nend\nfunction R.merge(a,b)\n    assert(type(a)=='table' and a.entries and type(b)=='table' and b.entries,'merge expects Maps')\n    local name = a.kind == 'Map' and '' or a.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(a.order) do R.set(out,e.key,e.value) end\n    for _,e in ipairs(b.order) do R.set(out,e.key,e.value) end\n    return out\nend\nfunction R.map_values(m,fn)\n    assert(type(m)=='table' and m.entries,'map_values expects a Map')\n    local name = m.kind == 'Map' and '' or m.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(m.order) do R.set(out,e.key,fn(e.value)) end\n    return out\nend\nfunction R.put(m,key,value)\n    assert(type(m)=='table' and m.entries,'put expects a Map')\n    R.set(m,key,value)\n    return m\nend\nfunction R.update(m,key,fn)\n    assert(type(m)=='table' and m.entries,'update expects a Map')\n    local current = R.get(m,key)\n    if current == nil then return m end\n    R.set(m,key,fn(current))\n    return m\nend\n\n-- ---- files, environment and paths ----\nlocal function io_available() return type(io)=='table' and io.open ~= nil end\nfunction R.cli_args()\n    local out = R.list()\n    if type(arg) ~= 'table' then return out end\n    local n = 0\n    for k in pairs(arg) do if type(k)=='number' and k > n then n = k end end\n    for i=1,n do out[#out+1] = tostring(arg[i]) end\n    return out\nend\nfunction R.env(name)\n    assert(type(name)=='string','env expects a variable name')\n    local ok,value = pcall(function() return os.getenv(name) end)\n    if not ok or value == nil then return R.None end\n    return R.Some(value)\nend\nfunction R.read_file(path)\n    assert(type(path)=='string','read_file expects a path')\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'rb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local data = f:read('*a')\n    f:close()\n    if data == nil then return R.Err('cannot read file') end\n    return R.Ok(data)\nend\nfunction R.write_file(path,data)\n    assert(type(path)=='string','write_file expects a path')\n    if type(data) ~= 'string' then data = R.str(data) end\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'wb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local ok,writeErr = f:write(data)\n    f:close()\n    if not ok then return R.Err(writeErr or 'cannot write file') end\n    return R.Ok(true)\nend\nfunction R.read_stdin()\n    if type(io) ~= 'table' or io.read == nil then return R.Err('io library unavailable') end\n    local data = io.read('*a')\n    if data == nil then return R.Err('cannot read stdin') end\n    return R.Ok(data)\nend\nfunction R.exit(code)\n    local n = code and tonumber(R.numberKey(code)) or 0\n    if os and os.exit then os.exit(n) end\n    return R.None\nend\nfunction R.path_join(a,b)\n    assert(type(a)=='string' and type(b)=='string','path_join expects strings')\n    if b:sub(1,1) == '/' or a == '' then return b end\n    if b == '' then return a end\n    if a:sub(-1) == '/' then return a..b end\n    return a..'/'..b\nend\nfunction R.path_dirname(path)\n    assert(type(path)=='string','path_dirname expects a string')\n    local trimmed = path:gsub('/+$','')\n    local i = trimmed:match('^.*()/')\n    if not i then return '.' end\n    if i == 1 then return '/' end\n    return trimmed:sub(1,i-1)\nend\nfunction R.path_basename(path)\n    assert(type(path)=='string','path_basename expects a string')\n    local trimmed = path:gsub('/+$','')\n    return trimmed:match('([^/]*)$') or ''\nend\nfunction R.path_ext(path)\n    assert(type(path)=='string','path_ext expects a string')\n    local base = path:match('([^/]*)$') or ''\n    local dot = base:match('()%.')\n    while dot do\n        local nextDot = base:match('()%.',dot+1)\n        if not nextDot then break end\n        dot = nextDot\n    end\n    if not dot or dot == 1 then return '' end\n    return base:sub(dot)\nend\nend\n\n\ndo\nlocal unpack = table.unpack or unpack\nlocal function wrap(lib,name)\n    return function(...)\n        local fn=assert(lib and lib[name], 'Lua library function unavailable: '..name)\n        local args = {...}\n        for i=1,#args do\n            local v=args[i]\n            if type(v)=='table' and R.numeric(v) then\n                args[i]=tonumber(R.numberKey(v))\n            end\n        end\n        local result = fn(unpack(args))\n        if result == nil then return R.None end\n        return result\n    end\nend\nR.Lua = {__module=true}\nR.Lua.string={__module=true}\nR.Lua.string.len=wrap(string,\"len\")\nR.Lua.string.lower=wrap(string,\"lower\")\nR.Lua.string.upper=wrap(string,\"upper\")\nR.Lua.string.reverse=wrap(string,\"reverse\")\nR.Lua.string.sub=wrap(string,\"sub\")\nR.Lua.string.rep=wrap(string,\"rep\")\nR.Lua.string.char=wrap(string,\"char\")\nR.Lua.string.format=wrap(string,\"format\")\nR.Lua.string.find=wrap(string,\"find\")\nR.Lua.string.match=wrap(string,\"match\")\nR.Lua.string.gmatch=wrap(string,\"gmatch\")\nR.Lua.string.gsub=wrap(string,\"gsub\")\nR.Lua.string.byte=wrap(string,\"byte\")\nR.Lua.math={__module=true}\nR.Lua.math.abs=wrap(math,\"abs\")\nR.Lua.math.ceil=wrap(math,\"ceil\")\nR.Lua.math.floor=wrap(math,\"floor\")\nR.Lua.math.sqrt=wrap(math,\"sqrt\")\nR.Lua.math.exp=wrap(math,\"exp\")\nR.Lua.math.log=wrap(math,\"log\")\nR.Lua.math.sin=wrap(math,\"sin\")\nR.Lua.math.cos=wrap(math,\"cos\")\nR.Lua.math.tan=wrap(math,\"tan\")\nR.Lua.math.rad=wrap(math,\"rad\")\nR.Lua.math.deg=wrap(math,\"deg\")\nR.Lua.math.min=wrap(math,\"min\")\nR.Lua.math.max=wrap(math,\"max\")\nR.Lua.math.fmod=wrap(math,\"fmod\")\nR.Lua.math.modf=function(x) local a,c=math.modf(tonumber(R.numberKey(x)) or x); return R.tuple(a,c) end\nR.Lua.math.random=wrap(math,\"random\")\nR.Lua.math.randomseed=wrap(math,\"randomseed\")\nR.Lua.table={__module=true}\nR.Lua.table.concat=wrap(table,\"concat\")\nR.Lua.table.insert=wrap(table,\"insert\")\nR.Lua.table.remove=wrap(table,\"remove\")\nR.Lua.table.sort=wrap(table,\"sort\")\nR.Lua.table.pack=wrap(table,\"pack\")\nR.Lua.os={__module=true}\nR.Lua.os.clock=wrap(os,\"clock\")\nR.Lua.os.time=wrap(os,\"time\")\nR.Lua.os.date=wrap(os,\"date\")\nend\n\n\ndo\n-- R.typed asserts on mismatch and can return false on success.\nfunction R.patternTyped(v,t,G)\n    local ok = pcall(R.typed,v,t,G)\n    return ok\nend\nfunction R.patternShape(v,tag)\n    return not v.entries and (v.tag==true)==tag\nend\nfunction R.patternMap(v,name)\n    return type(v)=='table' and v.entries~=nil and (name=='' or R.is(v,name))\nend\nfunction R.patternList(v,n)\n    return R.is(v,'List') and R.len(v)>=n\nend\nfunction R.patternPrefix(v,p)\n    return type(v)=='string' and v:sub(1,#p)==p\nend\nfunction R.patternAfter(v,p)\n    return v:sub(#p+1)\nend\nfunction R.patternArgs(a,k,names,rest,kw)\n    if not rest and #a>#names then return false end\n    local used={}\n    local count=0\n    for i,name in ipairs(names) do\n        if i<=#a then\n            if name and R.get(k,name)~=nil then return false end\n        else\n            if not name or used[name] or R.get(k,name)==nil then return false end\n            used[name]=true\n            count=count+1\n        end\n    end\n    return kw or count==R.len(k)\nend\nfunction R.patternArg(a,k,i,name)\n    if i<#a then return R.get(a,i) end\n    return R.get(k,name)\nend\nfunction R.patternRest(a,n)\n    local t=R.list()\n    for i=n+1,#a do t[#t+1]=a[i] end\n    return t\nend\nfunction R.patternKeys(k,names)\n    local used,t={},R.map('',{})\n    for _,name in ipairs(names) do if name then used[name]=true end end\n    for _,e in ipairs(k.order) do\n        if not used[e.key] then R.set(t,e.key,e.value) end\n    end\n    return t\nend\nend\n\nlocal P = {}\nP[\"filter\"] = R.fn(\"filter\",assert(R[\"filter\"]),\"Keep the elements for which predicate returns true. Returns a new list in encounter order and leaves the input unchanged.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2, 3].filter(|n|{n > 1})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 3]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"map\"] = R.fn(\"map\",assert(R[\"transform\"]),\"Apply transform to each element and return the results in a new list.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2].map(|n|{n * 2})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 4]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"transform\"] = R.fn(\"transform\",assert(R[\"transform\"]),\"Apply a function to each element and collect the results in order.\")\nP[\"size\"] = R.fn(\"size\",assert(R[\"size\"]),\"Count the elements in a collection, entries in a map, or bytes in a string.\")\nP[\"len\"] = R.fn(\"len\",assert(R[\"len\"]),\"Return the number of elements, map entries, or string bytes.\")\nP[\"empty\"] = R.fn(\"empty\",assert(R[\"empty\"]),\"Return true if the collection has no elements.\")\nP[\"all\"] = R.fn(\"all\",assert(R[\"all\"]),\"Return true if every element satisfies predicate. An empty input returns true.\")\nP[\"any\"] = R.fn(\"any\",assert(R[\"any\"]),\"Return true as soon as an element satisfies predicate. An empty input returns false.\")\nP[\"for_each\"] = R.fn(\"for_each\",assert(R[\"for_each\"]),\"Call action once for each element in iteration order.\")\nP[\"sum\"] = R.fn(\"sum\",assert(R[\"sum\"]),\"Add all elements, starting from zero.\")\nP[\"reduce\"] = R.fn(\"reduce\",assert(R[\"reduce\"]),\"Combine elements from left to right. Without an initial value the first element becomes the accumulator.\")\nP[\"fold\"] = R.fn(\"fold\",assert(R[\"fold\"]),\"Start with initial and call combine(accumulator, element) for each element.\")\nP[\"collect\"] = R.fn(\"collect\",assert(R[\"collect\"]),\"Copy an iterable into a new list, consuming an iterator if supplied.\")\nP[\"enumerate\"] = R.fn(\"enumerate\",assert(R[\"enumerate\"]),\"Yield (index, element) pairs. The first index defaults to zero.\")\nP[\"range\"] = R.fn(\"range\",assert(R[\"range\"]),\"Yield numbers up to but excluding stop. Start defaults to zero and step to one. The step must be nonzero.\")\nP[\"zip\"] = R.fn(\"zip\",assert(R[\"zip\"]),\"Pair corresponding elements in order, stopping at the shorter input.\")\nP[\"keys\"] = R.fn(\"keys\",assert(R[\"keys\"]),\"Return the keys in insertion order.\")\nP[\"values\"] = R.fn(\"values\",assert(R[\"values\"]),\"Return the values in key insertion order.\")\nP[\"at\"] = R.fn(\"at\",assert(R[\"at\"]),\"Return the element at a zero-based index. An invalid index raises an error.\")\nP[\"front\"] = R.fn(\"front\",assert(R[\"front\"]),\"Return the first element. An empty list raises an error.\")\nP[\"back\"] = R.fn(\"back\",assert(R[\"back\"]),\"Return the last element. An empty list raises an error.\")\nP[\"capacity\"] = R.fn(\"capacity\",assert(R[\"capacity\"]),\"Return the logical capacity, which is at least the current size.\")\nP[\"reserve\"] = R.fn(\"reserve\",assert(R[\"reserve\"]),\"Raise the logical capacity to at least count without changing the size.\")\nP[\"shrink_to_fit\"] = R.fn(\"shrink_to_fit\",assert(R[\"shrink_to_fit\"]),\"Set the logical capacity to the current size and return the same list.\")\nP[\"insert\"] = R.fn(\"insert\",assert(R[\"insert\"]),\"Insert value before the zero-based index and return the modified list.\")\nP[\"push_back\"] = R.fn(\"push_back\",assert(R[\"push_back\"]),\"Append value in place and return the same list.\")\nP[\"push_front\"] = R.fn(\"push_front\",assert(R[\"push_front\"]),\"Insert value at the beginning and return the modified list.\")\nP[\"push\"] = R.fn(\"push\",assert(R[\"push_back\"]),\"Append value in place. Alias for push_back.\")\nP[\"append\"] = R.fn(\"append\",assert(R[\"push_back\"]),\"Append one value and return the modified list.\")\nP[\"emplace_back\"] = R.fn(\"emplace_back\",assert(R[\"push_back\"]),\"Append one value in place. Alias for push_back.\")\nP[\"remove\"] = R.fn(\"remove\",assert(R[\"remove\"]),\"Remove and return the element at a zero-based index.\")\nP[\"pop_back\"] = R.fn(\"pop_back\",assert(R[\"pop_back\"]),\"Remove and return the last element. An empty list raises an error.\")\nP[\"pop_front\"] = R.fn(\"pop_front\",assert(R[\"pop_front\"]),\"Remove and return the first element. An empty list raises an error.\")\nP[\"pop\"] = R.fn(\"pop\",assert(R[\"pop_back\"]),\"Remove and return the last element. Alias for pop_back.\")\nP[\"erase\"] = R.fn(\"erase\",assert(R[\"erase\"]),\"Remove a key or index, or erase the half-open interval [start, stop) in place.\")\nP[\"clear\"] = R.fn(\"clear\",assert(R[\"clear\"]),\"Remove all elements or entries and return the same collection.\")\nP[\"resize\"] = R.fn(\"resize\",assert(R[\"resize\"]),\"Change the list size in place. New positions hold fill, defaulting to None.\")\nP[\"extend\"] = R.fn(\"extend\",assert(R[\"extend\"]),\"Append every element of other and return the modified list.\")\nP[\"assign\"] = R.fn(\"assign\",assert(R[\"listAssign\"]),\"Replace the contents with elements from another iterable or count copies of value.\")\nP[\"slice\"] = R.fn(\"slice\",assert(R[\"slice\"]),\"Copy elements from start inclusive to stop exclusive. Omitted bounds default to zero and the list size.\")\nP[\"swap\"] = R.fn(\"swap\",assert(R[\"swap\"]),\"Exchange the contents of two lists or swap two indexed elements in place.\")\nP[\"reverse\"] = R.fn(\"reverse\",assert(R[\"reverse\"]),\"Reverse the list in place and return it.\")\nP[\"sort\"] = R.fn(\"sort\",assert(R[\"sort\"]),\"Sort the list in place. An optional comparator returns true when its first argument belongs before its second.\")\nP[\"sorted\"] = R.fn(\"sorted\",assert(R[\"sorted\"]),\"Return a sorted copy without changing the input. The optional comparator must not block.\")\nP[\"find_if\"] = R.fn(\"find_if\",assert(R[\"find_if\"]),\"Return the zero-based index of the first matching element, or -1 if none matches.\")\nP[\"find\"] = R.fn(\"find\",assert(R[\"find\"]),\"Return the first zero-based index of value, or -1 if absent.\")\nP[\"contains\"] = R.fn(\"contains\",assert(R[\"contains\"]),\"Test whether the collection contains value. For maps this tests key membership.\")\nP[\"count\"] = R.fn(\"count\",assert(R[\"count\"]),\"Count the elements equal to value.\")\nP[\"split\"] = R.fn(\"split\",assert(R[\"split\"]),\"Split text by a literal separator. An empty separator splits into UTF-8 characters.\")\nP[\"join\"] = R.fn(\"join\",assert(R[\"join\"]),\"Join values with a separator. With one task argument, wait for the spawned task.\")\nP[\"lower\"] = R.fn(\"lower\",assert(R[\"lower\"]),\"Convert ASCII letters to lowercase.\")\nP[\"upper\"] = R.fn(\"upper\",assert(R[\"upper\"]),\"Convert ASCII letters to uppercase.\")\nP[\"trim\"] = R.fn(\"trim\",assert(R[\"trim\"]),\"Remove leading and trailing whitespace.\")\nP[\"trim_start\"] = R.fn(\"trim_start\",assert(R[\"trim_start\"]),\"Remove leading whitespace.\")\nP[\"trim_end\"] = R.fn(\"trim_end\",assert(R[\"trim_end\"]),\"Remove trailing whitespace.\")\nP[\"starts_with\"] = R.fn(\"starts_with\",assert(R[\"starts_with\"]),\"Return true when text starts with prefix.\")\nP[\"ends_with\"] = R.fn(\"ends_with\",assert(R[\"ends_with\"]),\"Return true when text ends with suffix.\")\nP[\"replace\"] = R.fn(\"replace\",assert(R[\"replace\"]),\"Replace every plain occurrence of old with new.\")\nP[\"utf8_len\"] = R.fn(\"utf8_len\",assert(R[\"utf8_len\"]),\"Count Unicode code points in text.\")\nP[\"utf8_chars\"] = R.fn(\"utf8_chars\",assert(R[\"utf8_chars\"]),\"Split text into single UTF-8 characters.\")\nP[\"utf8_slice\"] = R.fn(\"utf8_slice\",assert(R[\"utf8_slice\"]),\"Extract a zero-based half-open slice by Unicode code points.\")\nP[\"is_some\"] = R.fn(\"is_some\",assert(R[\"is_some\"]),\"Return true when value is Some.\")\nP[\"is_none\"] = R.fn(\"is_none\",assert(R[\"is_none\"]),\"Return true when value is None.\")\nP[\"is_ok\"] = R.fn(\"is_ok\",assert(R[\"is_ok\"]),\"Return true when value is Ok.\")\nP[\"is_err\"] = R.fn(\"is_err\",assert(R[\"is_err\"]),\"Return true when value is Err.\")\nP[\"ok\"] = R.fn(\"ok\",assert(R[\"ok\"]),\"Convert a Result to Option: Ok(x) becomes Some(x), Err becomes None.\")\nP[\"err\"] = R.fn(\"err\",assert(R[\"err\"]),\"Convert a Result to Option: Err(e) becomes Some(e), Ok becomes None.\")\nP[\"unwrap\"] = R.fn(\"unwrap\",assert(R[\"unwrap\"]),\"Unwrap Ok or Some, raising an error for Err or None.\")\nP[\"unwrap_err\"] = R.fn(\"unwrap_err\",assert(R[\"unwrap_err\"]),\"Unwrap the error of Err, raising an error for Ok.\")\nP[\"expect\"] = R.fn(\"expect\",assert(R[\"expect\"]),\"Unwrap Ok or Some, raising message with the failing value otherwise.\")\nP[\"expect_err\"] = R.fn(\"expect_err\",assert(R[\"expect_err\"]),\"Unwrap Err, raising message with Ok otherwise.\")\nP[\"unwrap_or\"] = R.fn(\"unwrap_or\",assert(R[\"unwrap_or\"]),\"Return the contained value, or fallback for Err and None.\")\nP[\"unwrap_or_else\"] = R.fn(\"unwrap_or_else\",assert(R[\"unwrap_or_else\"]),\"Return the contained value, or call fallback lazily for Err or None.\")\nP[\"map_err\"] = R.fn(\"map_err\",assert(R[\"map_err\"]),\"Transform an Err value, leaving Ok and Option values unchanged.\")\nP[\"and_then\"] = R.fn(\"and_then\",assert(R[\"and_then\"]),\"Chain Option or Result computations without nested matching.\")\nP[\"or_else\"] = R.fn(\"or_else\",assert(R[\"or_else\"]),\"Return the value when present, otherwise call a fallback producing a value.\")\nP[\"or\"] = R.fn(\"or\",assert(R[\"option_or\"]),\"Return the value when present, otherwise return the fallback value.\")\nP[\"ok_or\"] = R.fn(\"ok_or\",assert(R[\"ok_or\"]),\"Convert None to Err(err) and Some(x) to Ok(x).\")\nP[\"ok_or_else\"] = R.fn(\"ok_or_else\",assert(R[\"ok_or_else\"]),\"Convert None to Err(fallback()) and Some(x) to Ok(x).\")\nP[\"is_some_and\"] = R.fn(\"is_some_and\",assert(R[\"is_some_and\"]),\"Return true when Some exists and satisfies predicate.\")\nP[\"is_ok_and\"] = R.fn(\"is_ok_and\",assert(R[\"is_ok_and\"]),\"Return true when Ok exists and satisfies predicate.\")\nP[\"inspect\"] = R.fn(\"inspect\",assert(R[\"inspect\"]),\"Call action on the contained value when present and return the original value.\")\nP[\"map_or\"] = R.fn(\"map_or\",assert(R[\"map_or\"]),\"Map or return a default value when Err or None.\")\nP[\"map_or_else\"] = R.fn(\"map_or_else\",assert(R[\"map_or_else\"]),\"Map or call a lazy default function when Err or None.\")\nP[\"flatten\"] = R.fn(\"flatten\",assert(R[\"flatten\"]),\"Flatten a nested Option or Result by one level.\")\nP[\"flat_map\"] = R.fn(\"flat_map\",assert(R[\"flat_map\"]),\"Map each element to an iterable and concatenate the results.\")\nP[\"filter_map\"] = R.fn(\"filter_map\",assert(R[\"filter_map\"]),\"Map elements and keep only Some results.\")\nP[\"partition\"] = R.fn(\"partition\",assert(R[\"partition\"]),\"Split elements into a tuple of passing and failing lists.\")\nP[\"group_by\"] = R.fn(\"group_by\",assert(R[\"group_by\"]),\"Group elements into a Map keyed by the result of key.\")\nP[\"unique\"] = R.fn(\"unique\",assert(R[\"unique\"]),\"Remove duplicate elements while preserving first occurrence order.\")\nP[\"take\"] = R.fn(\"take\",assert(R[\"take\"]),\"Return at most count elements from the front.\")\nP[\"skip\"] = R.fn(\"skip\",assert(R[\"skip\"]),\"Return elements after skipping the first count.\")\nP[\"take_while\"] = R.fn(\"take_while\",assert(R[\"take_while\"]),\"Take elements while predicate is true.\")\nP[\"skip_while\"] = R.fn(\"skip_while\",assert(R[\"skip_while\"]),\"Skip elements while predicate is true, then keep the rest.\")\nP[\"min_by\"] = R.fn(\"min_by\",assert(R[\"min_by\"]),\"Return Some(element) with the smallest key, or None when empty.\")\nP[\"max_by\"] = R.fn(\"max_by\",assert(R[\"max_by\"]),\"Return Some(element) with the largest key, or None when empty.\")\nP[\"sort_by\"] = R.fn(\"sort_by\",assert(R[\"sort_by\"]),\"Return a copy sorted by the key returned from keyfn.\")\nP[\"index_of\"] = R.fn(\"index_of\",assert(R[\"index_of\"]),\"Return the zero-based index of value, or -1 when absent.\")\nP[\"sum_by\"] = R.fn(\"sum_by\",assert(R[\"sum_by\"]),\"Sum values produced by fn for every element.\")\nP[\"entries\"] = R.fn(\"entries\",assert(R[\"entries\"]),\"Return key-value pairs in insertion order.\")\nP[\"has_key\"] = R.fn(\"has_key\",assert(R[\"has_key\"]),\"Return true when key exists in the map.\")\nP[\"get_or\"] = R.fn(\"get_or\",assert(R[\"get_or\"]),\"Return the value for key, or fallback when the key is absent.\")\nP[\"merge\"] = R.fn(\"merge\",assert(R[\"merge\"]),\"Return a new map containing entries of left and right; right wins on duplicates.\")\nP[\"map_values\"] = R.fn(\"map_values\",assert(R[\"map_values\"]),\"Return a new map with transform applied to each entry value.\")\nP[\"put\"] = R.fn(\"put\",assert(R[\"put\"]),\"Set a key in place and return the map.\")\nP[\"update\"] = R.fn(\"update\",assert(R[\"update\"]),\"Replace an existing value with transform(value) and return the map.\")\nP[\"abs\"] = R.fn(\"abs\",assert(R[\"abs\"]),\"Return the absolute value.\")\nP[\"min\"] = R.fn(\"min\",assert(R[\"min\"]),\"Return the smaller of two numbers.\")\nP[\"max\"] = R.fn(\"max\",assert(R[\"max\"]),\"Return the larger of two numbers.\")\nP[\"clamp\"] = R.fn(\"clamp\",assert(R[\"clamp\"]),\"Clamp x into the inclusive range [low, high].\")\nP[\"floor\"] = R.fn(\"floor\",assert(R[\"floor\"]),\"Round down to an integer.\")\nP[\"ceil\"] = R.fn(\"ceil\",assert(R[\"ceil\"]),\"Round up to an integer.\")\nP[\"round\"] = R.fn(\"round\",assert(R[\"round\"]),\"Round to the nearest integer, halves away from zero.\")\nP[\"gcd\"] = R.fn(\"gcd\",assert(R[\"gcd\"]),\"Return the greatest common divisor of two integers.\")\nP[\"divmod\"] = R.fn(\"divmod\",assert(R[\"divmod\"]),\"Return the integer quotient and remainder as a tuple.\")\nP[\"parse_int\"] = R.fn(\"parse_int\",assert(R[\"parse_int\"]),\"Parse a decimal integer, returning None when invalid.\")\nP[\"parse_decimal\"] = R.fn(\"parse_decimal\",assert(R[\"parse_decimal\"]),\"Parse a decimal number, returning None when invalid.\")\nP[\"sqrt\"] = R.fn(\"sqrt\",assert(R[\"sqrt\"]),\"Return the square root with high-precision decimal iteration.\")\nP[\"pow\"] = R.fn(\"pow\",assert(R[\"pow\"]),\"Raise x to an integer power.\")\nP[\"random\"] = R.fn(\"random\",assert(R[\"random\"]),\"Return a random decimal in [0, 1).\")\nP[\"random_int\"] = R.fn(\"random_int\",assert(R[\"random_int\"]),\"Return a random integer in [low, high].\")\nP[\"random_seed\"] = R.fn(\"random_seed\",assert(R[\"random_seed\"]),\"Seed the pseudo-random generator.\")\nP[\"cli_args\"] = R.fn(\"cli_args\",assert(R[\"cli_args\"]),\"Return command line arguments as a list of strings.\")\nP[\"env\"] = R.fn(\"env\",assert(R[\"env\"]),\"Read an environment variable as Option'Str.\")\nP[\"read_file\"] = R.fn(\"read_file\",assert(R[\"read_file\"]),\"Read a whole file as Result'Str'Str.\")\nP[\"write_file\"] = R.fn(\"write_file\",assert(R[\"write_file\"]),\"Write text to a file, returning Ok(true) or Err(message).\")\nP[\"read_stdin\"] = R.fn(\"read_stdin\",assert(R[\"read_stdin\"]),\"Read all of standard input as Result'Str'Str.\")\nP[\"exit\"] = R.fn(\"exit\",assert(R[\"exit\"]),\"Exit the process with an integer status code.\")\nP[\"path_join\"] = R.fn(\"path_join\",assert(R[\"path_join\"]),\"Join two path segments.\")\nP[\"path_dirname\"] = R.fn(\"path_dirname\",assert(R[\"path_dirname\"]),\"Return the directory portion of a path.\")\nP[\"path_basename\"] = R.fn(\"path_basename\",assert(R[\"path_basename\"]),\"Return the final component of a path.\")\nP[\"path_ext\"] = R.fn(\"path_ext\",assert(R[\"path_ext\"]),\"Return the final extension including the dot, or an empty string.\")\n\n\n") end

end
return R.None
end end
error("no matching clause for runtime_bundle") end)
v931["runtime_bundle"] = v932
local v933
v933 = R.fn("main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v934 = R.call(P["cli_args"])
if R.bin("<",R.call(P["len"],v934),R.num("2")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
local v935 = R.call(P["unwrap"],R.call(P["read_file"],R.get(v934,R.num("0"))))
local v936 = R.call(v1["lex"],v935)
local v937 = R.list(v936,R.num("0"),false,R.list())
local v938 = R.call(v47["parse_program"],v937)
local v939 = R.list(R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list())
R.call(v889["resolve_uses"],v938,R.call(P["path_dirname"],R.get(v934,R.num("0"))),v939)
local v940 = R.call(v414["gen_program"],v938,v939)
R.call(P["unwrap"],R.call(P["write_file"],R.get(v934,R.num("1")),R.bin("+",R.bin("+",R.bin("+",R.call(v931["runtime_bundle"]),"\n"),v940),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for main") end)
R.call(v933)

end
