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
v48 = R.fn("fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v83 = R.patternArg(A,K,0,"msg")

do
R.call(R["print"],R.bin("+","simpc: ",v83))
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
local v84 = R.patternArg(A,K,0,"ps")

do
local v85 = R.get(v84,R.num("0"))
local v86 = R.get(v84,R.num("1"))
if R.bin("<",v86,R.call(P["len"],v85)) then
do return R.get(v85,v86) end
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
local v87 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v49,v87),R.num("1")) end

end
return R.None
end end
error("no matching clause for tt") end)
v47["tt"] = v50
v51 = R.fn("tk_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v88 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v49,v88),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk_kind") end)
v47["tk_kind"] = v51
v52 = R.fn("next_tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v89 = R.patternArg(A,K,0,"ps")

do
local v90 = R.get(v89,R.num("0"))
local v91 = R.bin("+",R.get(v89,R.num("1")),R.num("1"))
if R.bin("<",v91,R.call(P["len"],v90)) then
do return R.get(R.get(v90,v91),R.num("1")) end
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
local v92 = R.patternArg(A,K,0,"ps")
local v93 = R.patternArg(A,K,1,"offset")

do
local v94 = R.get(v92,R.num("0"))
local v95 = R.bin("+",R.get(v92,R.num("1")),v93)
if R.bin("<",v95,R.call(P["len"],v94)) then
do return R.get(v94,v95) end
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
local v96 = R.patternArg(A,K,0,"ps")

do
R.set(v96,R.num("1"),R.bin("+",R.get(v96,R.num("1")),R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for adv") end)
v47["adv"] = v54
v55 = R.fn("eat",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v97 = R.patternArg(A,K,0,"ps")
local v98 = R.patternArg(A,K,1,"text")

do
if R.bin("==",R.call(v50,v97),v98) then
R.call(v54,v97)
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
local v99 = R.patternArg(A,K,0,"ps")
local v100 = R.patternArg(A,K,1,"text")

do
if (not R.call(v55,v99,v100)) then
R.call(v48,R.bin("+",R.bin("+",R.bin("+","expected ",v100)," got "),R.call(v50,v99)))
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
local v101 = R.patternArg(A,K,0,"ps")
local v102 = R.patternArg(A,K,1,"kind")

do
if R.bin("!=",R.call(v51,v101),v102) then
R.call(v48,R.bin("+",R.bin("+",R.bin("+","expected ",v102)," token got "),R.call(v51,v101)))
end
R.call(v54,v101)
do return R["None"] end

end
return R.None
end end
error("no matching clause for need_kind") end)
v47["need_kind"] = v57
v58 = R.fn("end_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v103 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v51,v103),"nl") then
R.call(v54,v103)
elseif (R.bin(">",R.call(P["len"],v103),R.num("2")) and R.get(v103,R.num("2"))) then
R.set(v103,R.num("2"),false)
else
R.call(v57,v103,"nl")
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
local v104 = R.patternArg(A,K,0,"oper")

do
if (R.bin("==",v104,"or") or R.bin("==",v104,"||")) then
do return R.num("1") end
end
if (R.bin("==",v104,"and") or R.bin("==",v104,"&&")) then
do return R.num("2") end
end
if (((((R.bin("==",v104,"==") or R.bin("==",v104,"!=")) or R.bin("==",v104,"<")) or R.bin("==",v104,"<=")) or R.bin("==",v104,">")) or R.bin("==",v104,">=")) then
do return R.num("3") end
end
if (R.bin("==",v104,"+") or R.bin("==",v104,"-")) then
do return R.num("4") end
end
if ((R.bin("==",v104,"*") or R.bin("==",v104,"/")) or R.bin("==",v104,"%")) then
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
local v105 = R.patternArg(A,K,0,"ps")

do
local v106 = R.list()
while R.bin("!=",R.call(v51,v105),"eof") do
if R.bin("==",R.call(v51,v105),"nl") then
R.call(v54,v105)
else
R.call(P["push_back"],v106,R.call(v71,v105))
end
end
do return v106 end

end
return R.None
end end
error("no matching clause for parse_program") end)
v47["parse_program"] = v60
v61 = R.fn("parse_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v107 = R.patternArg(A,K,0,"ps")

do
R.call(v57,v107,"nl")
R.call(v57,v107,"indent")
local v108 = R.list()
while (R.bin("!=",R.call(v51,v107),"dedent") and R.bin("!=",R.call(v51,v107),"eof")) do
if R.bin("==",R.call(v51,v107),"nl") then
R.call(v54,v107)
else
R.call(P["push_back"],v108,R.call(v71,v107))
end
end
R.call(v57,v107,"dedent")
do return v108 end

end
return R.None
end end
error("no matching clause for parse_block") end)
v47["parse_block"] = v61
v62 = R.fn("parse_if",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v109 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v109)
local v110 = R.list()
local v111 = R.call(v72,v109)
R.call(v56,v109,":")
local v112 = R.call(v61,v109)
R.call(P["push_back"],v110,R.list(v111,v112))
while R.bin("==",R.call(v50,v109),"elif") do
R.call(v54,v109)
local v113 = R.call(v72,v109)
R.call(v56,v109,":")
local v114 = R.call(v61,v109)
R.call(P["push_back"],v110,R.list(v113,v114))
end
local v115 = R.list()
if R.bin("==",R.call(v50,v109),"else") then
R.call(v54,v109)
R.call(v56,v109,":")
v115 = R.assign(v115,R.call(v61,v109))
end
do return R.list("if",v110,v115) end

end
return R.None
end end
error("no matching clause for parse_if") end)
v47["parse_if"] = v62
v63 = R.fn("parse_while",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v116 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v116)
local v117 = R.call(v72,v116)
R.call(v56,v116,":")
local v118 = R.call(v61,v116)
do return R.list("while",v117,v118) end

end
return R.None
end end
error("no matching clause for parse_while") end)
v47["parse_while"] = v63
v64 = R.fn("parse_pattern_multi",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v119 = R.patternArg(A,K,0,"ps")

do
local v120 = R.call(v67,v119)
if (not R.call(v55,v119,",")) then
do return v120 end
end
local v121 = R.list(v120)
while true do
R.call(P["push_back"],v121,R.call(v67,v119))
if (not R.call(v55,v119,",")) then
break
end
end
do return R.list("ptuple",v121) end

end
return R.None
end end
error("no matching clause for parse_pattern_multi") end)
v47["parse_pattern_multi"] = v64
v65 = R.fn("parse_for",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v122 = R.patternArg(A,K,0,"ps")
local v123 = R.patternArg(A,K,1,"kind")

do
R.call(v54,v122)
local v124 = R.call(v64,v122)
R.call(v56,v122,"in")
local v125 = R.call(v72,v122)
R.call(v56,v122,":")
local v126 = R.call(v61,v122)
if R.bin("==",v123,"efor") then
do return R.list("for",v124,v125,v126,true) end
end
do return R.list("for",v124,v125,v126,false) end

end
return R.None
end end
error("no matching clause for parse_for") end)
v47["parse_for"] = v65
v66 = R.fn("parse_map_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","typ"},false,false) then
local v127 = R.patternArg(A,K,0,"ps")
local v128 = R.patternArg(A,K,1,"typ")

do
local v129 = R.list()
local v130 = R.list()
if (not R.call(v55,v127,"}")) then
while true do
local v131 = R.call(v49,v127)
local v132 = R.get(v131,R.num("0"))
local v133 = R.get(v131,R.num("1"))
if R.bin("==",v132,"atom") then
R.call(v54,v127)
local v134 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v133,R.num("2"),R.call(P["len"],v133))
R.call(P["push_back"],v129,R.list("atom",v134))
if R.call(v55,v127,":") then
R.call(P["push_back"],v130,R.call(v67,v127))
else
R.call(P["push_back"],v130,R.list("pvar",v134))
end
elseif R.bin("==",v132,"str") then
R.call(v54,v127)
R.call(P["push_back"],v129,R.list("str",v133))
R.call(v56,v127,":")
R.call(P["push_back"],v130,R.call(v67,v127))
elseif R.bin("==",v133,"[") then
R.call(v54,v127)
local v135 = R.call(v72,v127)
R.call(v56,v127,"]")
R.call(v56,v127,":")
R.call(P["push_back"],v129,v135)
R.call(P["push_back"],v130,R.call(v67,v127))
elseif R.bin("==",v132,"name") then
R.call(v54,v127)
R.call(P["push_back"],v129,R.list("atom",v133))
if R.call(v55,v127,":") then
R.call(P["push_back"],v130,R.call(v67,v127))
else
R.call(P["push_back"],v130,R.list("pvar",v133))
end
else
R.call(v48,R.bin("+","bad map pattern key ",v133))
break
end
if (not R.call(v55,v127,",")) then
R.call(v56,v127,"}")
break
end
end
end
do return R.list("pmap",v128,v129,v130) end

end
return R.None
end end
error("no matching clause for parse_map_pattern") end)
v47["parse_map_pattern"] = v66
v67 = R.fn("parse_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v136 = R.patternArg(A,K,0,"ps")

do
local v137 = R.call(v49,v136)
local v138 = R.get(v137,R.num("0"))
local v139 = R.get(v137,R.num("1"))
if R.bin("==",v139,"{") then
R.call(v54,v136)
do return R.call(v66,v136,"") end
end
if ((R.bin("==",v138,"name") and R.bin("==",R.call(v52,v136),"%")) and R.bin("==",R.get(R.call(v53,v136,R.num("2")),R.num("1")),"{")) then
R.call(v54,v136)
R.call(v54,v136)
R.call(v54,v136)
do return R.call(v66,v136,v139) end
end
if R.bin("==",v139,"_") then
R.call(v54,v136)
do return R.list("pwild") end
end
if R.bin("==",v138,"num") then
R.call(v54,v136)
do return R.list("plit",R.list("num",v139)) end
end
if R.bin("==",v138,"str") then
R.call(v54,v136)
do return R.list("plit",R.list("str",v139)) end
end
if R.bin("==",v138,"atom") then
R.call(v54,v136)
local v140 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v139,R.num("2"),R.call(P["len"],v139))
do return R.list("plit",R.list("atom",v140)) end
end
if (R.bin("==",v139,"true") or R.bin("==",v139,"false")) then
R.call(v54,v136)
do return R.list("plit",R.list("bool",v139)) end
end
if R.bin("==",v139,"None") then
R.call(v54,v136)
do return R.list("plit",R.list("none")) end
end
if R.bin("==",v139,"[") then
R.call(v54,v136)
local v141 = R.list()
local v142 = R.list()
if (not R.call(v55,v136,"]")) then
while true do
R.call(P["push_back"],v141,R.call(v67,v136))
if R.call(v55,v136,"|") then
v142 = R.assign(v142,R.list(R.call(v67,v136)))
R.call(v56,v136,"]")
break
end
if (not R.call(v55,v136,",")) then
R.call(v56,v136,"]")
break
end
end
end
do return R.list("plist",v141,v142) end
end
if R.bin("==",v139,"(") then
R.call(v54,v136)
local v143 = R.list()
if (not R.call(v55,v136,")")) then
while true do
R.call(P["push_back"],v143,R.call(v67,v136))
if (not R.call(v55,v136,",")) then
R.call(v56,v136,")")
break
end
end
end
do return R.list("ptuple",v143) end
end
if R.bin("==",v138,"name") then
R.call(v54,v136)
if R.bin("==",R.call(v50,v136),"(") then
R.call(v54,v136)
local v144 = R.list()
if (not R.call(v55,v136,")")) then
while true do
R.call(P["push_back"],v144,R.call(v67,v136))
if (not R.call(v55,v136,",")) then
R.call(v56,v136,")")
break
end
end
end
do return R.list("ptag",v139,v144) end
end
do return R.list("pvar",v139) end
end
R.call(v48,R.bin("+","bad pattern token ",v139))
do return R.list("pwild") end

end
return R.None
end end
error("no matching clause for parse_pattern") end)
v47["parse_pattern"] = v67
v68 = R.fn("parse_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v145 = R.patternArg(A,K,0,"ps")

do
R.call(v56,v145,"(")
local v146 = R.list()
local v147 = R.list()
if (not R.call(v55,v145,")")) then
while true do
R.call(P["push_back"],v146,R.call(v67,v145))
if R.call(v55,v145,":") then
while (((R.bin("!=",R.call(v50,v145),",") and R.bin("!=",R.call(v50,v145),")")) and R.bin("!=",R.call(v50,v145),"")) and R.bin("!=",R.call(v50,v145),"\\\\")) do
R.call(v54,v145)
end
end
if R.call(v55,v145,"\\\\") then
R.call(P["push_back"],v147,R.list(R.call(v72,v145)))
else
R.call(P["push_back"],v147,R.list())
end
if (not R.call(v55,v145,",")) then
R.call(v56,v145,")")
break
end
end
end
do return R.list(v146,v147) end

end
return R.None
end end
error("no matching clause for parse_params") end)
v47["parse_params"] = v68
v69 = R.fn("parse_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v148 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v148)
local v149 = R.call(v50,v148)
R.call(v54,v148)
local v150 = R.list()
while true do
if R.bin("==",R.call(v50,v148),"(") then
local v151 = R.call(v68,v148)
local v152 = R.get(v151,R.num("0"))
local v153 = R.get(v151,R.num("1"))
local v154 = R.list()
if R.call(v55,v148,"when") then
v154 = R.assign(v154,R.list(R.call(v72,v148)))
end
if R.call(v55,v148,":") then
while (R.bin("!=",R.call(v50,v148),"=") and R.bin("!=",R.call(v50,v148),"")) do
R.call(v54,v148)
end
end
R.call(v56,v148,"=")
local v155 = R.call(v61,v148)
R.call(P["push_back"],v150,R.list(v152,v153,v154,v155))
else
R.call(v48,"expected function parameters")
break
end
if (R.bin("==",R.call(v50,v148),"fun") and R.bin("==",R.call(v52,v148),v149)) then
R.call(v54,v148)
R.call(v54,v148)
else
break
end
end
do return R.list("fun",v149,v150) end

end
return R.None
end end
error("no matching clause for parse_function") end)
v47["parse_function"] = v69
v70 = R.fn("parse_use",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v156 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v156)
local v157 = R.call(v50,v156)
R.call(v54,v156)
local v158 = "module"
local v159 = R.list()
if R.bin("==",R.call(v50,v156),"...") then
R.call(v54,v156)
v158 = R.assign(v158,"all")
elseif R.call(v55,v156,".") then
if R.bin("==",R.call(v50,v156),"...") then
R.call(v54,v156)
v158 = R.assign(v158,"all")
elseif R.call(v55,v156,"{") then
v158 = R.assign(v158,"group")
if (not R.call(v55,v156,"}")) then
while true do
R.call(P["push_back"],v159,R.call(v50,v156))
R.call(v54,v156)
if (not R.call(v55,v156,",")) then
R.call(v56,v156,"}")
break
end
end
end
else
v158 = R.assign(v158,"member")
R.call(P["push_back"],v159,R.call(v50,v156))
R.call(v54,v156)
end
end
R.call(v58,v156)
do return R.list("use",v157,v158,v159) end

end
return R.None
end end
error("no matching clause for parse_use") end)
v47["parse_use"] = v70
v71 = R.fn("parse_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v160 = R.patternArg(A,K,0,"ps")

do
local v161 = R.call(v49,v160)
local v162 = R.get(v161,R.num("1"))
if R.bin("==",v162,"use") then
do return R.call(v70,v160) end
end
if R.bin("==",v162,"fun") then
do return R.call(v69,v160) end
end
if R.bin("==",v162,"if") then
do return R.call(v62,v160) end
end
if R.bin("==",v162,"while") then
do return R.call(v63,v160) end
end
if (R.bin("==",v162,"for") or R.bin("==",v162,"efor")) then
do return R.call(v65,v160,v162) end
end
if R.bin("==",v162,"return") then
R.call(v54,v160)
if R.bin("==",R.call(v51,v160),"nl") then
R.call(v57,v160,"nl")
do return R.list("return",R.list("none")) end
end
local v163 = R.call(v72,v160)
R.call(v58,v160)
do return R.list("return",v163) end
end
if R.bin("==",v162,"break") then
R.call(v54,v160)
if R.bin("==",R.call(v51,v160),"nl") then
R.call(v57,v160,"nl")
do return R.list("break") end
end
local v164 = R.call(v72,v160)
R.call(v58,v160)
do return R.list("break_value",v164) end
end
if (R.bin("==",R.get(v161,R.num("0")),"name") and R.bin("==",R.call(v52,v160),":=")) then
R.call(v54,v160)
R.call(v54,v160)
local v165 = R.call(v72,v160)
R.call(v58,v160)
do return R.list("decl",v162,v165) end
end
local v166 = R.call(v72,v160)
if R.bin("==",R.call(v50,v160),"=") then
R.call(v54,v160)
local v167 = R.call(v72,v160)
R.call(v58,v160)
do return R.list("assign",v166,v167) end
end
R.call(v58,v160)
do return R.list("expr",v166) end

end
return R.None
end end
error("no matching clause for parse_statement") end)
v47["parse_statement"] = v71
v72 = R.fn("parse_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v168 = R.patternArg(A,K,0,"ps")

do
do return R.call(v73,v168,R.num("1")) end

end
return R.None
end end
error("no matching clause for parse_expr") end)
v47["parse_expr"] = v72
v73 = R.fn("parse_binary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","minp"},false,false) then
local v169 = R.patternArg(A,K,0,"ps")
local v170 = R.patternArg(A,K,1,"minp")

do
local v171 = R.call(v74,v169)
while true do
local v172 = R.call(v50,v169)
local v173 = R.call(v59,v172)
if (R.bin("==",v173,R.num("0")) or R.bin("<",v173,v170)) then
break
end
R.call(v54,v169)
local v174 = R.call(v73,v169,R.bin("+",v173,R.num("1")))
v171 = R.assign(v171,R.list("binary",v172,v171,v174))
end
do return v171 end

end
return R.None
end end
error("no matching clause for parse_binary") end)
v47["parse_binary"] = v73
v74 = R.fn("parse_unary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v175 = R.patternArg(A,K,0,"ps")

do
local v176 = R.call(v50,v175)
if ((R.bin("==",v176,"-") or R.bin("==",v176,"not")) or R.bin("==",v176,"!")) then
R.call(v54,v175)
do return R.list("unary",v176,R.call(v74,v175)) end
end
do return R.call(v75,v175) end

end
return R.None
end end
error("no matching clause for parse_unary") end)
v47["parse_unary"] = v74
v75 = R.fn("parse_postfix",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v177 = R.patternArg(A,K,0,"ps")

do
local v178 = R.call(v82,v177)
while true do
if R.bin("==",R.call(v50,v177),"(") then
R.call(v54,v177)
local v179 = R.list()
if (not R.call(v55,v177,")")) then
while true do
R.call(P["push_back"],v179,R.call(v72,v177))
if (not R.call(v55,v177,",")) then
R.call(v56,v177,")")
break
end
end
end
v178 = R.assign(v178,R.list("call",v178,v179))
elseif R.bin("==",R.call(v50,v177),".") then
R.call(v54,v177)
local v180 = R.call(v50,v177)
R.call(v54,v177)
v178 = R.assign(v178,R.list("field",v178,v180))
elseif R.bin("==",R.call(v50,v177),"[") then
R.call(v54,v177)
local v181 = R.call(v72,v177)
R.call(v56,v177,"]")
v178 = R.assign(v178,R.list("index",v178,v181))
else
break
end
end
do return v178 end

end
return R.None
end end
error("no matching clause for parse_postfix") end)
v47["parse_postfix"] = v75
v76 = R.fn("parse_map_entries",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","map_keys","vals"},false,false) then
local v182 = R.patternArg(A,K,0,"ps")
local v183 = R.patternArg(A,K,1,"map_keys")
local v184 = R.patternArg(A,K,2,"vals")

do
while (not R.call(v55,v182,"}")) do
local v185 = R.call(v49,v182)
local v186 = R.get(v185,R.num("0"))
local v187 = R.get(v185,R.num("1"))
if R.bin("==",v186,"atom") then
R.call(v54,v182)
local v188 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v187,R.num("2"),R.call(P["len"],v187))
R.call(P["push_back"],v183,R.list("atom",v188))
if R.call(v55,v182,":") then
R.call(P["push_back"],v184,R.call(v72,v182))
else
R.call(P["push_back"],v184,R.list("var",v188))
end
elseif R.bin("==",v186,"str") then
R.call(v54,v182)
R.call(P["push_back"],v183,R.list("str",v187))
R.call(v56,v182,":")
R.call(P["push_back"],v184,R.call(v72,v182))
elseif R.bin("==",v187,"[") then
R.call(v54,v182)
local v189 = R.call(v72,v182)
R.call(v56,v182,"]")
R.call(v56,v182,":")
R.call(P["push_back"],v183,v189)
R.call(P["push_back"],v184,R.call(v72,v182))
elseif R.bin("==",v186,"name") then
R.call(v54,v182)
R.call(P["push_back"],v183,R.list("atom",v187))
R.call(v56,v182,":")
R.call(P["push_back"],v184,R.call(v72,v182))
else
R.call(v48,R.bin("+","bad map key ",v187))
break
end
if (not R.call(v55,v182,",")) then
R.call(v56,v182,"}")
break
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_map_entries") end)
v47["parse_map_entries"] = v76
v77 = R.fn("parse_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v190 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v51,v190),"nl") then
do return R.list(R.call(v61,v190),true) end
end
local v191 = R.call(v72,v190)
do return R.list(R.list(R.list("expr",v191)),false) end

end
return R.None
end end
error("no matching clause for parse_branch_body") end)
v47["parse_branch_body"] = v77
v78 = R.fn("parse_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v192 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v192)
local v193 = R.list()
local v194 = R.call(v72,v192)
R.call(v56,v192,":")
local v195 = R.call(v77,v192)
R.call(P["push_back"],v193,R.list(v194,R.get(v195,R.num("0"))))
local v196 = R.get(v195,R.num("1"))
while R.bin("==",R.call(v50,v192),"elif") do
R.call(v54,v192)
local v197 = R.call(v72,v192)
R.call(v56,v192,":")
local v198 = R.call(v77,v192)
R.call(P["push_back"],v193,R.list(v197,R.get(v198,R.num("0"))))
v196 = R.assign(v196,R.get(v198,R.num("1")))
end
local v199 = R.list()
if R.bin("==",R.call(v50,v192),"else") then
R.call(v54,v192)
R.call(v56,v192,":")
local v200 = R.call(v77,v192)
v199 = R.assign(v199,R.get(v200,R.num("0")))
v196 = R.assign(v196,R.get(v200,R.num("1")))
end
if v196 then
R.set(v192,R.num("2"),true)
end
do return R.list("ifexpr",v193,v199) end

end
return R.None
end end
error("no matching clause for parse_if_expr") end)
v47["parse_if_expr"] = v78
v79 = R.fn("parse_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v201 = R.patternArg(A,K,0,"ps")

do
R.call(v54,v201)
local v202 = R.list(R.call(v72,v201))
while R.call(v55,v201,",") do
R.call(P["push_back"],v202,R.call(v72,v201))
end
R.call(v56,v201,":")
R.call(v57,v201,"nl")
R.call(v57,v201,"indent")
local v203 = R.list()
while (R.bin("!=",R.call(v51,v201),"dedent") and R.bin("!=",R.call(v51,v201),"eof")) do
if R.bin("==",R.call(v51,v201),"nl") then
R.call(v54,v201)
else
local v204 = R.call(v64,v201)
local v205 = R.list()
if R.call(v55,v201,"when") then
v205 = R.assign(v205,R.list(R.call(v72,v201)))
end
R.call(v56,v201,"=>")
local v206 = R.list()
if R.bin("==",R.call(v51,v201),"nl") then
v206 = R.assign(v206,R.call(v61,v201))
elseif (R.bin("==",R.call(v50,v201),"_") and R.bin("==",R.call(v52,v201),"")) then
R.call(v54,v201)
R.call(v57,v201,"nl")
else
local v207 = R.call(v72,v201)
v206 = R.assign(v206,R.list(R.list("expr",v207)))
R.call(v58,v201)
end
R.call(P["push_back"],v203,R.list(v204,v205,v206))
end
end
R.call(v57,v201,"dedent")
R.set(v201,R.num("2"),true)
do return R.list("matchexpr",v202,v203) end

end
return R.None
end end
error("no matching clause for parse_match_expr") end)
v47["parse_match_expr"] = v79
v80 = R.fn("parse_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v208 = R.patternArg(A,K,0,"ps")
local v209 = R.patternArg(A,K,1,"kind")

do
R.call(v54,v208)
if R.bin("==",v209,"while") then
local v210 = R.call(v72,v208)
R.call(v56,v208,":")
local v211 = R.call(v61,v208)
R.set(v208,R.num("2"),true)
do return R.list("loopexpr","while",v210,R.list(),R.list(),v211) end
end
if (R.bin("==",v209,"for") or R.bin("==",v209,"efor")) then
local v212 = R.call(v64,v208)
R.call(v56,v208,"in")
local v213 = R.call(v72,v208)
R.call(v56,v208,":")
local v214 = R.call(v61,v208)
R.set(v208,R.num("2"),true)
do return R.list("loopexpr",v209,R.list("none"),v212,v213,v214) end
end
R.call(v56,v208,":")
local v215 = R.call(v61,v208)
R.set(v208,R.num("2"),true)
do return R.list("loopexpr","loop",R.list("none"),R.list(),R.list(),v215) end

end
return R.None
end end
error("no matching clause for parse_loop_expr") end)
v47["parse_loop_expr"] = v80
v81 = R.fn("parse_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v216 = R.patternArg(A,K,0,"ps")

do
local v217 = R.list()
if R.call(v55,v216,"}") then
do return v217 end
end
while true do
local v218 = R.call(v49,v216)
local v219 = R.get(v218,R.num("1"))
if R.bin("==",v219,"return") then
R.call(v54,v216)
if (R.bin("==",R.call(v50,v216),"}") or R.bin("==",R.call(v50,v216),";")) then
R.call(P["push_back"],v217,R.list("return",R.list("none")))
else
R.call(P["push_back"],v217,R.list("return",R.call(v72,v216)))
end
elseif R.bin("==",v219,"break") then
R.call(v54,v216)
if (R.bin("==",R.call(v50,v216),"}") or R.bin("==",R.call(v50,v216),";")) then
R.call(P["push_back"],v217,R.list("break"))
else
R.call(P["push_back"],v217,R.list("break_value",R.call(v72,v216)))
end
elseif (R.bin("==",R.get(v218,R.num("0")),"name") and R.bin("==",R.call(v52,v216),":=")) then
R.call(v54,v216)
R.call(v54,v216)
R.call(P["push_back"],v217,R.list("decl",v219,R.call(v72,v216)))
else
local v220 = R.call(v72,v216)
if R.bin("==",R.call(v50,v216),"=") then
R.call(v54,v216)
R.call(P["push_back"],v217,R.list("assign",v220,R.call(v72,v216)))
else
R.call(P["push_back"],v217,R.list("expr",v220))
end
end
if R.call(v55,v216,"}") then
break
end
R.call(v56,v216,";")
if R.call(v55,v216,"}") then
break
end
end
do return v217 end

end
return R.None
end end
error("no matching clause for parse_closure_body") end)
v47["parse_closure_body"] = v81
v82 = R.fn("parse_primary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v221 = R.patternArg(A,K,0,"ps")

do
local v222 = R.call(v49,v221)
local v223 = R.get(v222,R.num("0"))
local v224 = R.get(v222,R.num("1"))
if R.bin("==",v224,"if") then
do return R.call(v78,v221) end
end
if R.bin("==",v224,"match") then
do return R.call(v79,v221) end
end
if (((R.bin("==",v224,"loop") or R.bin("==",v224,"while")) or R.bin("==",v224,"for")) or R.bin("==",v224,"efor")) then
do return R.call(v80,v221,v224) end
end
if R.bin("==",v224,"{") then
R.call(v54,v221)
local v225 = R.list()
local v226 = R.list()
R.call(v76,v221,v225,v226)
do return R.list("maplit","",v225,v226) end
end
if ((R.bin("==",v223,"name") and R.bin("==",R.call(v52,v221),"%")) and R.bin("==",R.get(R.call(v53,v221,R.num("2")),R.num("1")),"{")) then
R.call(v54,v221)
R.call(v54,v221)
R.call(v54,v221)
local v227 = R.list()
local v228 = R.list()
R.call(v76,v221,v227,v228)
do return R.list("maplit",v224,v227,v228) end
end
if R.bin("==",v224,"(") then
R.call(v54,v221)
if R.call(v55,v221,")") then
do return R.list("tuple",R.list()) end
end
local v229 = R.call(v72,v221)
if R.call(v55,v221,")") then
do return v229 end
end
R.call(v56,v221,",")
local v230 = R.list(v229)
if (not R.call(v55,v221,")")) then
while true do
R.call(P["push_back"],v230,R.call(v72,v221))
if (not R.call(v55,v221,",")) then
R.call(v56,v221,")")
break
end
end
end
do return R.list("tuple",v230) end
end
if R.bin("==",v224,"[") then
R.call(v54,v221)
local v231 = R.list()
if (not R.call(v55,v221,"]")) then
while true do
R.call(P["push_back"],v231,R.call(v72,v221))
if (not R.call(v55,v221,",")) then
R.call(v56,v221,"]")
break
end
end
end
do return R.list("list",v231) end
end
if (R.bin("==",v224,"|") or R.bin("==",v224,"||")) then
R.call(v54,v221)
local v232 = R.list()
if (R.bin("==",v224,"|") and (not R.call(v55,v221,"|"))) then
while true do
R.call(P["push_back"],v232,R.call(v67,v221))
if R.call(v55,v221,":") then
while ((R.bin("!=",R.call(v50,v221),",") and R.bin("!=",R.call(v50,v221),"|")) and R.bin("!=",R.call(v50,v221),"")) do
R.call(v54,v221)
end
end
if (not R.call(v55,v221,",")) then
R.call(v56,v221,"|")
break
end
end
end
R.call(v56,v221,"{")
local v233 = R.call(v81,v221)
do return R.list("closure",v232,v233) end
end
R.call(v54,v221)
if R.bin("==",v223,"num") then
do return R.list("num",v224) end
end
if R.bin("==",v223,"str") then
do return R.list("str",v224) end
end
if (R.bin("==",v224,"true") or R.bin("==",v224,"false")) then
do return R.list("bool",v224) end
end
if R.bin("==",v224,"None") then
do return R.list("none") end
end
if R.bin("==",v223,"atom") then
local v234 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v224,R.num("2"),R.call(P["len"],v224))
do return R.list("atom",v234) end
end
if R.bin("==",v223,"name") then
do return R.list("var",v224) end
end
R.call(v48,R.bin("+","unexpected token ",v224))
do return R.list("none") end

end
return R.None
end end
error("no matching clause for parse_primary") end)
v47["parse_primary"] = v82
local v235 = {__module=true}
local v236
local v237
local v238
local v239
local v240
local v241
local v242
local v243
local v244
local v245
local v246
local v247
local v248
local v249
local v250
local v251
local v252
local v253
local v254
local v255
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
v236 = R.fn("builtin_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list("Lua","print","str","Some","Ok","Err","filter","map","transform","size","len","empty","all","any","for_each","sum","reduce","fold","collect","enumerate","range","zip","keys","values","at","front","back","capacity","reserve","shrink_to_fit","insert","push_back","push_front","push","append","emplace_back","remove","pop_back","pop_front","pop","erase","clear","resize","extend","assign","slice","swap","reverse","sort","sorted","find_if","find","contains","count","split","join","lower","upper","trim","trim_start","trim_end","starts_with","ends_with","replace","utf8_len","utf8_chars","utf8_slice","is_some","is_none","is_ok","is_err","ok","err","unwrap","unwrap_err","expect","expect_err","unwrap_or","unwrap_or_else","map_err","and_then","or_else","or","ok_or","ok_or_else","is_some_and","is_ok_and","inspect","map_or","map_or_else","flatten","flat_map","filter_map","partition","group_by","unique","take","skip","take_while","skip_while","min_by","max_by","sort_by","index_of","sum_by","entries","has_key","get_or","merge","map_values","put","update","abs","min","max","clamp","floor","ceil","round","gcd","divmod","parse_int","parse_decimal","sqrt","pow","random","random_int","random_seed","cli_args","env","read_file","write_file","read_stdin","exit","path_join","path_dirname","path_basename","path_ext") end

end
return R.None
end end
error("no matching clause for builtin_list") end)
v235["builtin_list"] = v236
v237 = R.fn("in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v271 = R.patternArg(A,K,0,"items")
local v272 = R.patternArg(A,K,1,"want")

do
for v273 in R.iter(v271) do
if true then
local v274 = v273

if R.bin("==",v274,v272) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_list") end)
v235["in_list"] = v237
v238 = R.fn("is_builtin",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v275 = R.patternArg(A,K,0,"name")

do
do return R.call(v237,R.call(v236),v275) end

end
return R.None
end end
error("no matching clause for is_builtin") end)
v235["is_builtin"] = v238
v239 = R.fn("builtin_ref",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v276 = R.patternArg(A,K,0,"name")

do
if (((((R.bin("==",v276,"Lua") or R.bin("==",v276,"print")) or R.bin("==",v276,"str")) or R.bin("==",v276,"Some")) or R.bin("==",v276,"Ok")) or R.bin("==",v276,"Err")) then
do return R.bin("+",R.bin("+","R[",R.call(v248,v276)),"]") end
end
do return R.bin("+",R.bin("+","P[",R.call(v248,v276)),"]") end

end
return R.None
end end
error("no matching clause for builtin_ref") end)
v235["builtin_ref"] = v239
v240 = R.fn("is_user_fn",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v277 = R.patternArg(A,K,0,"name")
local v278 = R.patternArg(A,K,1,"ctx")

do
do return R.call(v237,R.get(v278,R.num("0")),v277) end

end
return R.None
end end
error("no matching clause for is_user_fn") end)
v235["is_user_fn"] = v240
v241 = R.fn("add_local_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"out","name"},false,false) then
local v279 = R.patternArg(A,K,0,"out")
local v280 = R.patternArg(A,K,1,"name")

do
if (not R.call(v237,v279,v280)) then
R.call(P["push_back"],v279,v280)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_local_name") end)
v235["add_local_name"] = v241
v242 = R.fn("collect_pat_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","out"},false,false) then
local v281 = R.patternArg(A,K,0,"pat")
local v282 = R.patternArg(A,K,1,"out")

do
local v283 = R.get(v281,R.num("0"))
if R.bin("==",v283,"pvar") then
R.call(v241,v282,R.get(v281,R.num("1")))
elseif R.bin("==",v283,"plist") then
for v284 in R.iter(R.get(v281,R.num("1"))) do
if true then
local v285 = v284

R.call(v242,v285,v282)
end end
for v286 in R.iter(R.get(v281,R.num("2"))) do
if true then
local v287 = v286

R.call(v242,v287,v282)
end end
elseif R.bin("==",v283,"ptag") then
for v288 in R.iter(R.get(v281,R.num("2"))) do
if true then
local v289 = v288

R.call(v242,v289,v282)
end end
elseif R.bin("==",v283,"ptuple") then
for v290 in R.iter(R.get(v281,R.num("1"))) do
if true then
local v291 = v290

R.call(v242,v291,v282)
end end
elseif R.bin("==",v283,"pmap") then
for v292 in R.iter(R.get(v281,R.num("2"))) do
if true then
local v293 = v292

R.call(v243,v293,v282)
end end
for v294 in R.iter(R.get(v281,R.num("3"))) do
if true then
local v295 = v294

R.call(v242,v295,v282)
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_pat_locals") end)
v235["collect_pat_locals"] = v242
v243 = R.fn("collect_expr_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","out"},false,false) then
local v296 = R.patternArg(A,K,0,"node")
local v297 = R.patternArg(A,K,1,"out")

do
local v298 = R.get(v296,R.num("0"))
if R.bin("==",v298,"closure") then
for v299 in R.iter(R.get(v296,R.num("1"))) do
if true then
local v300 = v299

R.call(v242,v300,v297)
end end
R.call(v244,R.get(v296,R.num("2")),v297)
elseif R.bin("==",v298,"ifexpr") then
for v301 in R.iter(R.get(v296,R.num("1"))) do
if true then
local v302 = v301

R.call(v243,R.get(v302,R.num("0")),v297)
R.call(v244,R.get(v302,R.num("1")),v297)
end end
R.call(v244,R.get(v296,R.num("2")),v297)
elseif R.bin("==",v298,"matchexpr") then
for v303 in R.iter(R.get(v296,R.num("1"))) do
if true then
local v304 = v303

R.call(v243,v304,v297)
end end
for v305 in R.iter(R.get(v296,R.num("2"))) do
if true then
local v306 = v305

R.call(v242,R.get(v306,R.num("0")),v297)
for v307 in R.iter(R.get(v306,R.num("1"))) do
if true then
local v308 = v307

R.call(v243,v308,v297)
end end
R.call(v244,R.get(v306,R.num("2")),v297)
end end
elseif R.bin("==",v298,"loopexpr") then
R.call(v243,R.get(v296,R.num("2")),v297)
if R.bin(">",R.call(P["len"],R.get(v296,R.num("3"))),R.num("0")) then
R.call(v242,R.get(v296,R.num("3")),v297)
end
if R.bin(">",R.call(P["len"],R.get(v296,R.num("4"))),R.num("0")) then
R.call(v243,R.get(v296,R.num("4")),v297)
end
R.call(v244,R.get(v296,R.num("5")),v297)
elseif R.bin("==",v298,"call") then
R.call(v243,R.get(v296,R.num("1")),v297)
for v309 in R.iter(R.get(v296,R.num("2"))) do
if true then
local v310 = v309

R.call(v243,v310,v297)
end end
elseif R.bin("==",v298,"field") then
R.call(v243,R.get(v296,R.num("1")),v297)
elseif R.bin("==",v298,"index") then
R.call(v243,R.get(v296,R.num("1")),v297)
R.call(v243,R.get(v296,R.num("2")),v297)
elseif (R.bin("==",v298,"list") or R.bin("==",v298,"tuple")) then
for v311 in R.iter(R.get(v296,R.num("1"))) do
if true then
local v312 = v311

R.call(v243,v312,v297)
end end
elseif R.bin("==",v298,"maplit") then
for v313 in R.iter(R.get(v296,R.num("2"))) do
if true then
local v314 = v313

R.call(v243,v314,v297)
end end
for v315 in R.iter(R.get(v296,R.num("3"))) do
if true then
local v316 = v315

R.call(v243,v316,v297)
end end
elseif R.bin("==",v298,"unary") then
R.call(v243,R.get(v296,R.num("2")),v297)
elseif R.bin("==",v298,"binary") then
R.call(v243,R.get(v296,R.num("2")),v297)
R.call(v243,R.get(v296,R.num("3")),v297)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_expr_locals") end)
v235["collect_expr_locals"] = v243
v244 = R.fn("collect_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v317 = R.patternArg(A,K,0,"stmts")
local v318 = R.patternArg(A,K,1,"out")

do
for v319 in R.iter(v317) do
if true then
local v320 = v319

local v321 = R.get(v320,R.num("0"))
if R.bin("==",v321,"decl") then
R.call(v241,v318,R.get(v320,R.num("1")))
R.call(v243,R.get(v320,R.num("2")),v318)
elseif R.bin("==",v321,"assign") then
if R.bin("==",R.get(R.get(v320,R.num("1")),R.num("0")),"var") then
R.call(v241,v318,R.get(R.get(v320,R.num("1")),R.num("1")))
end
R.call(v243,R.get(v320,R.num("2")),v318)
elseif R.bin("==",v321,"expr") then
R.call(v243,R.get(v320,R.num("1")),v318)
elseif R.bin("==",v321,"return") then
R.call(v243,R.get(v320,R.num("1")),v318)
elseif R.bin("==",v321,"break_value") then
R.call(v243,R.get(v320,R.num("1")),v318)
elseif R.bin("==",v321,"if") then
for v322 in R.iter(R.get(v320,R.num("1"))) do
if true then
local v323 = v322

R.call(v243,R.get(v323,R.num("0")),v318)
R.call(v244,R.get(v323,R.num("1")),v318)
end end
R.call(v244,R.get(v320,R.num("2")),v318)
elseif R.bin("==",v321,"while") then
R.call(v243,R.get(v320,R.num("1")),v318)
R.call(v244,R.get(v320,R.num("2")),v318)
elseif R.bin("==",v321,"for") then
R.call(v242,R.get(v320,R.num("1")),v318)
R.call(v243,R.get(v320,R.num("2")),v318)
R.call(v244,R.get(v320,R.num("3")),v318)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_stmt_locals") end)
v235["collect_stmt_locals"] = v244
v245 = R.fn("child_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","extra"},false,false) then
local v324 = R.patternArg(A,K,0,"ctx")
local v325 = R.patternArg(A,K,1,"extra")

do
local v326 = R.list()
if R.bin(">",R.call(P["len"],v324),R.num("5")) then
for v327 in R.iter(R.get(v324,R.num("5"))) do
if true then
local v328 = v327

R.call(P["push_back"],v326,v328)
end end
end
for v329 in R.iter(v325) do
if true then
local v330 = v329

R.call(v241,v326,v330)
end end
do return R.list(R.get(v324,R.num("0")),R.get(v324,R.num("1")),R.get(v324,R.num("2")),R.get(v324,R.num("3")),R.get(v324,R.num("4")),v326) end

end
return R.None
end end
error("no matching clause for child_ctx") end)
v235["child_ctx"] = v245
v246 = R.fn("alias_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v331 = R.patternArg(A,K,0,"name")
local v332 = R.patternArg(A,K,1,"ctx")

do
for v333 in R.iter(R.get(v332,R.num("4"))) do
if true then
local v334 = v333

if R.bin("==",R.get(v334,R.num("0")),v331) then
do return R.get(v334,R.num("1")) end
end
end end
for v335 in R.iter(R.get(v332,R.num("1"))) do
if true then
local v336 = v335

if R.bin("==",R.get(v336,R.num("0")),v331) then
do return R.get(v336,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for alias_target") end)
v235["alias_target"] = v246
v247 = R.fn("module_field_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","field","ctx"},false,false) then
local v337 = R.patternArg(A,K,0,"root")
local v338 = R.patternArg(A,K,1,"field")
local v339 = R.patternArg(A,K,2,"ctx")

do
for v340 in R.iter(R.get(v339,R.num("2"))) do
if true then
local v341 = v340

if R.bin("==",R.get(v341,R.num("0")),v337) then
if R.call(v237,R.get(v341,R.num("1")),v338) then
do return R.bin("+",R.bin("+",R.bin("+","simp_",v337),"__"),v338) end
end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for module_field_target") end)
v235["module_field_target"] = v247
v248 = R.fn("lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v342 = R.patternArg(A,K,0,"s")

do
local v343 = R.list()
R.call(P["push_back"],v343,"\"")
local v344 = R.num("1")
local v345 = R.call(P["len"],v342)
while R.bin("<=",v344,v345) do
local v346 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v342,v344)
if R.bin("==",v346,R.num("34")) then
R.call(P["push_back"],v343,"\\\"")
elseif R.bin("==",v346,R.num("92")) then
R.call(P["push_back"],v343,"\\\\")
elseif R.bin("==",v346,R.num("10")) then
R.call(P["push_back"],v343,"\\n")
elseif R.bin("==",v346,R.num("13")) then
R.call(P["push_back"],v343,"\\r")
elseif R.bin("==",v346,R.num("9")) then
R.call(P["push_back"],v343,"\\t")
else
R.call(P["push_back"],v343,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v342,v344,v344))
end
v344 = R.assign(v344,R.bin("+",v344,R.num("1")))
end
R.call(P["push_back"],v343,"\"")
do return R.call(P["join"],v343,"") end

end
return R.None
end end
error("no matching clause for lua_quote") end)
v235["lua_quote"] = v248
v249 = R.fn("trim_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v347 = R.patternArg(A,K,0,"s")

do
local v348 = R.num("1")
local v349 = R.call(P["len"],v347)
while (R.bin("<=",v348,v349) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v347,v348),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v347,v348),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v347,v348),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v347,v348),R.num("13")))) do
v348 = R.assign(v348,R.bin("+",v348,R.num("1")))
end
while (R.bin(">=",v349,v348) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v347,v349),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v347,v349),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v347,v349),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v347,v349),R.num("13")))) do
v349 = R.assign(v349,R.bin("-",v349,R.num("1")))
end
if R.bin("<",v349,v348) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v347,v348,v349) end

end
return R.None
end end
error("no matching clause for trim_text") end)
v235["trim_text"] = v249
v250 = R.fn("interpolation_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","open_at","last"},false,false) then
local v350 = R.patternArg(A,K,0,"raw")
local v351 = R.patternArg(A,K,1,"open_at")
local v352 = R.patternArg(A,K,2,"last")

do
local v353 = R.num("1")
local v354 = R.bin("+",v351,R.num("1"))
local v355 = R.num("0")
while R.bin("<=",v354,v352) do
local v356 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v350,v354)
if R.bin("!=",v355,R.num("0")) then
if R.bin("==",v356,R.num("92")) then
v354 = R.assign(v354,R.bin("+",v354,R.num("2")))
elseif R.bin("==",v356,v355) then
v355 = R.assign(v355,R.num("0"))
v354 = R.assign(v354,R.bin("+",v354,R.num("1")))
else
v354 = R.assign(v354,R.bin("+",v354,R.num("1")))
end
elseif (R.bin("==",v356,R.num("34")) or R.bin("==",v356,R.num("96"))) then
v355 = R.assign(v355,v356)
v354 = R.assign(v354,R.bin("+",v354,R.num("1")))
elseif R.bin("==",v356,R.num("123")) then
v353 = R.assign(v353,R.bin("+",v353,R.num("1")))
v354 = R.assign(v354,R.bin("+",v354,R.num("1")))
elseif R.bin("==",v356,R.num("125")) then
v353 = R.assign(v353,R.bin("-",v353,R.num("1")))
if R.bin("==",v353,R.num("0")) then
do return v354 end
end
v354 = R.assign(v354,R.bin("+",v354,R.num("1")))
else
v354 = R.assign(v354,R.bin("+",v354,R.num("1")))
end
end
R.call(v47["fail"],"unterminated string interpolation")
do return v352 end

end
return R.None
end end
error("no matching clause for interpolation_end") end)
v235["interpolation_end"] = v250
v251 = R.fn("cg_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","ctx"},false,false) then
local v357 = R.patternArg(A,K,0,"raw")
local v358 = R.patternArg(A,K,1,"ctx")

do
local v359 = R.bin("-",R.call(P["len"],v357),R.num("1"))
local v360 = R.list()
local v361 = R.list()
local v362 = R.num("2")
while R.bin("<=",v362,v359) do
local v363 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v357,v362)
if R.bin("==",v363,R.num("92")) then
if R.bin(">",R.bin("+",v362,R.num("1")),v359) then
R.call(v47["fail"],"unterminated string escape")
end
local v364 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v357,R.bin("+",v362,R.num("1")))
if R.bin("==",v364,R.num("110")) then
R.call(P["push_back"],v361,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("10")))
elseif R.bin("==",v364,R.num("116")) then
R.call(P["push_back"],v361,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("9")))
elseif R.bin("==",v364,R.num("114")) then
R.call(P["push_back"],v361,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("13")))
elseif ((((((R.bin("==",v364,R.num("92")) or R.bin("==",v364,R.num("34"))) or R.bin("==",v364,R.num("39"))) or R.bin("==",v364,R.num("123"))) or R.bin("==",v364,R.num("125"))) or R.bin("==",v364,R.num("36"))) or R.bin("==",v364,R.num("35"))) then
R.call(P["push_back"],v361,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v364))
else
R.call(v47["fail"],R.bin("+","invalid string escape near ",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v357,v362,R.bin("+",v362,R.num("1")))))
end
v362 = R.assign(v362,R.bin("+",v362,R.num("2")))
elseif (R.bin("==",v363,R.num("123")) or (((R.bin("==",v363,R.num("36")) or R.bin("==",v363,R.num("35"))) and R.bin("<=",R.bin("+",v362,R.num("1")),v359)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v357,R.bin("+",v362,R.num("1"))),R.num("123")))) then
local v365 = v362
if (R.bin("==",v363,R.num("36")) or R.bin("==",v363,R.num("35"))) then
v365 = R.assign(v365,R.bin("+",v362,R.num("1")))
end
if R.bin(">",R.call(P["len"],v361),R.num("0")) then
R.call(P["push_back"],v360,R.call(v248,R.call(P["join"],v361,"")))
v361 = R.assign(v361,R.list())
end
local v366 = R.call(v250,v357,v365,v359)
local v367 = R.call(v249,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v357,R.bin("+",v365,R.num("1")),R.bin("-",v366,R.num("1"))))
if R.bin("==",v367,"") then
R.call(v47["fail"],"empty string interpolation")
end
local v368 = R.call(v1["lex"],v367)
local v369 = R.list(v368,R.num("0"),false)
local v370 = R.call(v47["parse_expr"],v369)
R.call(P["push_back"],v360,R.bin("+",R.bin("+","R.str(",R.call(v256,v370,v358)),")"))
v362 = R.assign(v362,R.bin("+",v366,R.num("1")))
else
R.call(P["push_back"],v361,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v357,v362,v362))
v362 = R.assign(v362,R.bin("+",v362,R.num("1")))
end
end
if R.bin(">",R.call(P["len"],v361),R.num("0")) then
R.call(P["push_back"],v360,R.call(v248,R.call(P["join"],v361,"")))
end
if R.bin("==",R.call(P["len"],v360),R.num("0")) then
do return "\"\"" end
end
if R.bin("==",R.call(P["len"],v360),R.num("1")) then
do return R.get(v360,R.num("0")) end
end
do return R.bin("+",R.bin("+","(",R.call(P["join"],v360," .. ")),")") end

end
return R.None
end end
error("no matching clause for cg_string") end)
v235["cg_string"] = v251
v252 = R.fn("spaces",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"level"},false,false) then
local v371 = R.patternArg(A,K,0,"level")

do
local v372 = R.list()
local v373 = R.num("0")
while R.bin("<",v373,v371) do
R.call(P["push_back"],v372,"    ")
v373 = R.assign(v373,R.bin("+",v373,R.num("1")))
end
do return R.call(P["join"],v372,"") end

end
return R.None
end end
error("no matching clause for spaces") end)
v235["spaces"] = v252
v253 = R.fn("cg_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","body","level","ctx"},false,false) then
local v374 = R.patternArg(A,K,0,"lines")
local v375 = R.patternArg(A,K,1,"body")
local v376 = R.patternArg(A,K,2,"level")
local v377 = R.patternArg(A,K,3,"ctx")

do
local v378 = R.num("0")
while R.bin("<",v378,R.call(P["len"],v375)) do
local v379 = R.get(v375,v378)
if (R.bin("==",v378,R.bin("-",R.call(P["len"],v375),R.num("1"))) and R.bin("==",R.get(v379,R.num("0")),"expr")) then
R.call(P["push_back"],v374,R.bin("+",R.bin("+",R.bin("+",R.call(v252,v376),"do return "),R.call(v256,R.get(v379,R.num("1")),v377))," end"))
else
R.call(v258,v374,v379,v376,v377)
end
v378 = R.assign(v378,R.bin("+",v378,R.num("1")))
end
R.call(P["push_back"],v374,R.bin("+",R.call(v252,v376),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_closure_body") end)
v235["cg_closure_body"] = v253
v254 = R.fn("cg_closure",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v380 = R.patternArg(A,K,0,"node")
local v381 = R.patternArg(A,K,1,"ctx")

do
local v382 = R.get(v380,R.num("1"))
local v383 = R.get(v380,R.num("2"))
local v384 = R.list()
for v385 in R.iter(v382) do
if true then
local v386 = v385

R.call(v242,v386,v384)
end end
R.call(v244,v383,v384)
local v387 = R.call(v245,v381,v384)
local v388 = R.list()
for v389 in R.iter(v382) do
if true then
local v390 = v389

R.call(P["push_back"],v388,R.call(v264,v390))
end end
local v391 = R.bin("+",R.bin("+","{",R.call(P["join"],v388,", ")),"}")
local v392 = R.list()
local v393 = R.list()
local v394 = R.list()
local v395 = R.num("0")
while R.bin("<",v395,R.call(P["len"],v382)) do
local v396 = R.call(v264,R.get(v382,v395))
local v397 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v395)),", "),v396),")")
local v398 = R.call(v265,R.get(v382,v395),v397,v394,v387)
if R.bin("!=",R.get(v398,R.num("0")),"true") then
R.call(P["push_back"],v392,R.get(v398,R.num("0")))
end
for v399 in R.iter(R.get(v398,R.num("1"))) do
if true then
local v400 = v399

R.call(P["push_back"],v393,v400)
end end
v395 = R.assign(v395,R.bin("+",v395,R.num("1")))
end
local v401 = R.bin("+",R.bin("+","R.patternArgs(A,K,",v391),",false,false)")
if R.bin(">",R.call(P["len"],v392),R.num("0")) then
v401 = R.assign(v401,R.bin("+",R.bin("+",v401," and "),R.call(P["join"],v392," and ")))
end
local v402 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v248,"<closure>")),",function(...) local A,K=R.args(...)"))
R.call(P["push_back"],v402,"    local G={}")
R.call(P["push_back"],v402,R.bin("+",R.bin("+","    if ",v401)," then"))
for v403 in R.iter(v393) do
if true then
local v404 = v403

R.call(P["push_back"],v402,R.bin("+","        ",v404))
end end
R.call(v253,v402,v383,R.num("3"),v387)
R.call(P["push_back"],v402,"    end")
R.call(P["push_back"],v402,R.bin("+",R.bin("+","    error(",R.call(v248,"no matching clause for <closure>")),")"))
R.call(P["push_back"],v402,"end)")
do return R.call(P["join"],v402,"\n") end

end
return R.None
end end
error("no matching clause for cg_closure") end)
v235["cg_closure"] = v254
v255 = R.fn("cg_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args","ctx"},false,false) then
local v405 = R.patternArg(A,K,0,"args")
local v406 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v405),R.num("0")) then
do return "" end
end
local v407 = R.list()
for v408 in R.iter(v405) do
if true then
local v409 = v408

R.call(P["push_back"],v407,R.call(v256,v409,v406))
end end
do return R.bin("+",", ",R.call(P["join"],v407,", ")) end

end
return R.None
end end
error("no matching clause for cg_args") end)
v235["cg_args"] = v255
v256 = R.fn("cg_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v410 = R.patternArg(A,K,0,"node")
local v411 = R.patternArg(A,K,1,"ctx")

do
local v412 = R.get(v410,R.num("0"))
if R.bin("==",v412,"num") then
do return R.bin("+",R.bin("+","R.num(",R.call(v248,R.get(v410,R.num("1")))),")") end
end
if R.bin("==",v412,"str") then
local v413 = R.get(v410,R.num("1"))
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v413,R.num("1"),R.num("1")),"`") then
local v414 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v413,R.num("2"),R.bin("-",R.call(P["len"],v413),R.num("1")))
do return R.call(v248,v414) end
end
do return R.call(v251,v413,v411) end
end
if R.bin("==",v412,"bool") then
do return R.get(v410,R.num("1")) end
end
if R.bin("==",v412,"none") then
do return "R.None" end
end
if R.bin("==",v412,"atom") then
do return R.bin("+",R.bin("+","R.atom(",R.call(v248,R.get(v410,R.num("1")))),")") end
end
if R.bin("==",v412,"var") then
local v415 = R.get(v410,R.num("1"))
if (R.bin(">",R.call(P["len"],v411),R.num("5")) and R.call(v237,R.get(v411,R.num("5")),v415)) then
do return R.bin("+","v_",v415) end
end
local v416 = R.call(v246,v415,v411)
if R.bin("!=",v416,"") then
do return v416 end
end
if R.call(v240,v415,v411) then
do return R.bin("+","simp_",v415) end
end
if R.call(v238,v415) then
do return R.call(v239,v415) end
end
do return R.bin("+","v_",v415) end
end
if R.bin("==",v412,"list") then
local v417 = R.get(v410,R.num("1"))
local v418 = R.list()
for v419 in R.iter(v417) do
if true then
local v420 = v419

R.call(P["push_back"],v418,R.call(v256,v420,v411))
end end
do return R.bin("+",R.bin("+","R.list(",R.call(P["join"],v418,", ")),")") end
end
if R.bin("==",v412,"tuple") then
local v421 = R.get(v410,R.num("1"))
local v422 = R.list()
for v423 in R.iter(v421) do
if true then
local v424 = v423

R.call(P["push_back"],v422,R.call(v256,v424,v411))
end end
do return R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v422,", ")),")") end
end
if R.bin("==",v412,"field") then
local v425 = R.get(v410,R.num("1"))
if (R.bin("==",R.get(v425,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v411),R.num("5")) and R.call(v237,R.get(v411,R.num("5")),R.get(v425,R.num("1")))))) then
local v426 = R.call(v247,R.get(v425,R.num("1")),R.get(v410,R.num("2")),v411)
if R.bin("!=",v426,"") then
do return v426 end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",R.call(v256,R.get(v410,R.num("1")),v411)),", "),R.call(v248,R.get(v410,R.num("2")))),")") end
end
if R.bin("==",v412,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v256,R.get(v410,R.num("1")),v411)),", "),R.call(v256,R.get(v410,R.num("2")),v411)),")") end
end
if R.bin("==",v412,"call") then
local v427 = R.get(v410,R.num("1"))
if R.bin("==",R.get(v427,R.num("0")),"field") then
local v428 = R.get(v427,R.num("1"))
local v429 = R.get(v427,R.num("2"))
if (R.bin("==",R.get(v428,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v411),R.num("5")) and R.call(v237,R.get(v411,R.num("5")),R.get(v428,R.num("1")))))) then
local v430 = R.call(v247,R.get(v428,R.num("1")),v429,v411)
if R.bin("!=",v430,"") then
do return R.bin("+",R.bin("+",R.bin("+","R.call(",v430),R.call(v255,R.get(v410,R.num("2")),v411)),")") end
end
end
local v431 = R.bin("+","v_",v429)
if (R.bin(">",R.call(P["len"],v411),R.num("5")) and R.call(v237,R.get(v411,R.num("5")),v429)) then
v431 = R.assign(v431,R.bin("+","v_",v429))
else
local v432 = R.call(v246,v429,v411)
if R.bin("!=",v432,"") then
v431 = R.assign(v431,v432)
elseif R.call(v240,v429,v411) then
v431 = R.assign(v431,R.bin("+","simp_",v429))
elseif R.call(v238,v429) then
v431 = R.assign(v431,R.call(v239,v429))
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.dot(",R.call(v256,v428,v411)),", "),R.call(v248,v429)),", "),v431),R.call(v255,R.get(v410,R.num("2")),v411)),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v256,v427,v411)),R.call(v255,R.get(v410,R.num("2")),v411)),")") end
end
if R.bin("==",v412,"closure") then
do return R.call(v254,v410,v411) end
end
if R.bin("==",v412,"maplit") then
local v433 = R.get(v410,R.num("1"))
local v434 = R.get(v410,R.num("2"))
local v435 = R.get(v410,R.num("3"))
local v436 = R.list()
local v437 = R.num("0")
while R.bin("<",v437,R.call(P["len"],v434)) do
R.call(P["push_back"],v436,R.call(v256,R.get(v434,v437),v411))
R.call(P["push_back"],v436,R.call(v256,R.get(v435,v437),v411))
v437 = R.assign(v437,R.bin("+",v437,R.num("1")))
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.map(",R.call(v248,v433)),",{"),R.call(P["join"],v436,",")),"})") end
end
if R.bin("==",v412,"ifexpr") then
do return R.call(v260,v410,v411) end
end
if R.bin("==",v412,"matchexpr") then
do return R.call(v261,v410,v411) end
end
if R.bin("==",v412,"loopexpr") then
do return R.call(v262,v410,v411) end
end
if R.bin("==",v412,"unary") then
local v438 = R.get(v410,R.num("1"))
local v439 = R.call(v256,R.get(v410,R.num("2")),v411)
if (R.bin("==",v438,"not") or R.bin("==",v438,"!")) then
do return R.bin("+",R.bin("+","(not ",v439),")") end
end
if R.bin("==",v438,"-") then
do return R.bin("+",R.bin("+","R.neg(",v439),")") end
end
do return v439 end
end
if R.bin("==",v412,"binary") then
local v440 = R.get(v410,R.num("1"))
local v441 = R.call(v256,R.get(v410,R.num("2")),v411)
local v442 = R.call(v256,R.get(v410,R.num("3")),v411)
if (R.bin("==",v440,"and") or R.bin("==",v440,"&&")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v441)," and "),v442),")") end
end
if (R.bin("==",v440,"or") or R.bin("==",v440,"||")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v441)," or "),v442),")") end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.bin(",R.call(v248,v440)),", "),v441),", "),v442),")") end
end
do return "R.None" end

end
return R.None
end end
error("no matching clause for cg_expr") end)
v235["cg_expr"] = v256
v257 = R.fn("cg_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v443 = R.patternArg(A,K,0,"lines")
local v444 = R.patternArg(A,K,1,"stmts")
local v445 = R.patternArg(A,K,2,"level")
local v446 = R.patternArg(A,K,3,"ctx")

do
for v447 in R.iter(v444) do
if true then
local v448 = v447

R.call(v258,v443,v448,v445,v446)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_body") end)
v235["cg_body"] = v257
v258 = R.fn("cg_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v449 = R.patternArg(A,K,0,"lines")
local v450 = R.patternArg(A,K,1,"node")
local v451 = R.patternArg(A,K,2,"level")
local v452 = R.patternArg(A,K,3,"ctx")

do
local v453 = R.call(v252,v451)
local v454 = R.get(v450,R.num("0"))
if R.bin("==",v454,"decl") then
R.call(P["push_back"],v449,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v453,"local v_"),R.get(v450,R.num("1")))," = "),R.call(v256,R.get(v450,R.num("2")),v452)))
elseif R.bin("==",v454,"assign") then
local v455 = R.get(v450,R.num("1"))
if R.bin("==",R.get(v455,R.num("0")),"var") then
R.call(P["push_back"],v449,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v453,"v_"),R.get(v455,R.num("1")))," = "),R.call(v256,R.get(v450,R.num("2")),v452)))
elseif R.bin("==",R.get(v455,R.num("0")),"index") then
R.call(P["push_back"],v449,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v453,"R.set("),R.call(v256,R.get(v455,R.num("1")),v452)),", "),R.call(v256,R.get(v455,R.num("2")),v452)),", "),R.call(v256,R.get(v450,R.num("2")),v452)),")"))
else
R.call(v47["fail"],"unsupported assignment target")
end
elseif R.bin("==",v454,"expr") then
R.call(P["push_back"],v449,R.bin("+",R.bin("+",R.bin("+",v453,"do local unused = "),R.call(v256,R.get(v450,R.num("1")),v452))," end"))
elseif R.bin("==",v454,"return") then
R.call(P["push_back"],v449,R.bin("+",R.bin("+",R.bin("+",v453,"do return "),R.call(v256,R.get(v450,R.num("1")),v452))," end"))
elseif R.bin("==",v454,"break") then
R.call(P["push_back"],v449,R.bin("+",v453,"do break end"))
elseif R.bin("==",v454,"break_value") then
R.call(P["push_back"],v449,R.bin("+",R.bin("+",R.bin("+",v453,"do _result = "),R.call(v256,R.get(v450,R.num("1")),v452)),"; break end"))
elseif R.bin("==",v454,"if") then
local v456 = R.get(v450,R.num("1"))
local v457 = R.get(v450,R.num("2"))
local v458 = true
for v459 in R.iter(v456) do
if true then
local v460 = v459

if v458 then
R.call(P["push_back"],v449,R.bin("+",R.bin("+",R.bin("+",v453,"if "),R.call(v256,R.get(v460,R.num("0")),v452))," then"))
v458 = R.assign(v458,false)
else
R.call(P["push_back"],v449,R.bin("+",R.bin("+",R.bin("+",v453,"elseif "),R.call(v256,R.get(v460,R.num("0")),v452))," then"))
end
R.call(v257,v449,R.get(v460,R.num("1")),R.bin("+",v451,R.num("1")),v452)
end end
if R.bin(">",R.call(P["len"],v457),R.num("0")) then
R.call(P["push_back"],v449,R.bin("+",v453,"else"))
R.call(v257,v449,v457,R.bin("+",v451,R.num("1")),v452)
end
R.call(P["push_back"],v449,R.bin("+",v453,"end"))
elseif R.bin("==",v454,"while") then
R.call(P["push_back"],v449,R.bin("+",R.bin("+",R.bin("+",v453,"while "),R.call(v256,R.get(v450,R.num("1")),v452))," do"))
R.call(v257,v449,R.get(v450,R.num("2")),R.bin("+",v451,R.num("1")),v452)
R.call(P["push_back"],v449,R.bin("+",v453,"end"))
elseif R.bin("==",v454,"for") then
local v461 = R.call(v256,R.get(v450,R.num("2")),v452)
if (R.bin(">",R.call(P["len"],v450),R.num("4")) and R.get(v450,R.num("4"))) then
v461 = R.assign(v461,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v461),")"))
end
R.call(P["push_back"],v449,R.bin("+",R.bin("+",R.bin("+",v453,"for _item in R.iter("),v461),") do"))
local v462 = R.list()
local v463 = R.call(v265,R.get(v450,R.num("1")),"_item",v462,v452)
if R.bin("!=",R.get(v463,R.num("0")),"true") then
R.call(P["push_back"],v449,R.bin("+",R.bin("+",R.bin("+",v453,"    if "),R.get(v463,R.num("0")))," then"))
for v464 in R.iter(R.get(v463,R.num("1"))) do
if true then
local v465 = v464

R.call(P["push_back"],v449,R.bin("+",R.bin("+",v453,"        "),v465))
end end
R.call(v257,v449,R.get(v450,R.num("3")),R.bin("+",v451,R.num("2")),v452)
R.call(P["push_back"],v449,R.bin("+",v453,"    end"))
else
for v466 in R.iter(R.get(v463,R.num("1"))) do
if true then
local v467 = v466

R.call(P["push_back"],v449,R.bin("+",R.bin("+",v453,"    "),v467))
end end
R.call(v257,v449,R.get(v450,R.num("3")),R.bin("+",v451,R.num("1")),v452)
end
R.call(P["push_back"],v449,R.bin("+",v453,"end"))
elseif R.bin("==",v454,"fun") then
do return R["None"] end
elseif R.bin("==",v454,"use") then
do return R["None"] end
else
R.call(v47["fail"],R.bin("+","unsupported statement ",v454))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_stmt") end)
v235["cg_stmt"] = v258
v259 = R.fn("cg_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v468 = R.patternArg(A,K,0,"lines")
local v469 = R.patternArg(A,K,1,"stmts")
local v470 = R.patternArg(A,K,2,"level")
local v471 = R.patternArg(A,K,3,"ctx")

do
local v472 = R.num("0")
while R.bin("<",v472,R.call(P["len"],v469)) do
if (R.bin("==",v472,R.bin("-",R.call(P["len"],v469),R.num("1"))) and R.bin("==",R.get(R.get(v469,v472),R.num("0")),"expr")) then
R.call(P["push_back"],v468,R.bin("+",R.bin("+",R.bin("+",R.call(v252,v470),"do return "),R.call(v256,R.get(R.get(v469,v472),R.num("1")),v471))," end"))
else
R.call(v258,v468,R.get(v469,v472),v470,v471)
end
v472 = R.assign(v472,R.bin("+",v472,R.num("1")))
end
R.call(P["push_back"],v468,R.bin("+",R.call(v252,v470),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_branch_body") end)
v235["cg_branch_body"] = v259
v260 = R.fn("cg_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v473 = R.patternArg(A,K,0,"node")
local v474 = R.patternArg(A,K,1,"ctx")

do
local v475 = R.list("(function()")
local v476 = R.get(v473,R.num("1"))
local v477 = R.get(v473,R.num("2"))
local v478 = true
for v479 in R.iter(v476) do
if true then
local v480 = v479

if v478 then
R.call(P["push_back"],v475,R.bin("+",R.bin("+","    if ",R.call(v256,R.get(v480,R.num("0")),v474))," then"))
v478 = R.assign(v478,false)
else
R.call(P["push_back"],v475,R.bin("+",R.bin("+","    elseif ",R.call(v256,R.get(v480,R.num("0")),v474))," then"))
end
R.call(v259,v475,R.get(v480,R.num("1")),R.num("2"),v474)
end end
if R.bin(">",R.call(P["len"],v477),R.num("0")) then
R.call(P["push_back"],v475,"    else")
R.call(v259,v475,v477,R.num("2"),v474)
end
R.call(P["push_back"],v475,"    end")
R.call(P["push_back"],v475,"    do return R.None end")
R.call(P["push_back"],v475,"end)()")
do return R.call(P["join"],v475,"\n") end

end
return R.None
end end
error("no matching clause for cg_if_expr") end)
v235["cg_if_expr"] = v260
v261 = R.fn("cg_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v481 = R.patternArg(A,K,0,"node")
local v482 = R.patternArg(A,K,1,"ctx")

do
local v483 = R.list("(function()")
local v484 = R.get(v481,R.num("1"))
local v485 = R.call(v256,R.get(v484,R.num("0")),v482)
if R.bin(">",R.call(P["len"],v484),R.num("1")) then
local v486 = R.list()
for v487 in R.iter(v484) do
if true then
local v488 = v487

R.call(P["push_back"],v486,R.call(v256,v488,v482))
end end
v485 = R.assign(v485,R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v486,", ")),")"))
end
R.call(P["push_back"],v483,R.bin("+","    local _match_val = ",v485))
for v489 in R.iter(R.get(v481,R.num("2"))) do
if true then
local v490 = v489

local v491 = R.get(v490,R.num("0"))
local v492 = R.get(v490,R.num("1"))
local v493 = R.get(v490,R.num("2"))
local v494 = R.list()
local v495 = R.call(v265,v491,"_match_val",v494,v482)
local v496 = R.get(v495,R.num("0"))
local v497 = R.get(v495,R.num("1"))
R.call(P["push_back"],v483,R.bin("+",R.bin("+","    if ",v496)," then"))
for v498 in R.iter(v497) do
if true then
local v499 = v498

R.call(P["push_back"],v483,R.bin("+","        ",v499))
end end
if R.bin(">",R.call(P["len"],v492),R.num("0")) then
R.call(P["push_back"],v483,R.bin("+",R.bin("+","        if ",R.call(v256,R.get(v492,R.num("0")),v482))," then"))
R.call(v259,v483,v493,R.num("3"),v482)
R.call(P["push_back"],v483,"        end")
else
R.call(v259,v483,v493,R.num("2"),v482)
end
R.call(P["push_back"],v483,"    end")
end end
R.call(P["push_back"],v483,"    do return R.None end")
R.call(P["push_back"],v483,"end)()")
do return R.call(P["join"],v483,"\n") end

end
return R.None
end end
error("no matching clause for cg_match_expr") end)
v235["cg_match_expr"] = v261
v262 = R.fn("cg_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v500 = R.patternArg(A,K,0,"node")
local v501 = R.patternArg(A,K,1,"ctx")

do
local v502 = R.list("(function()","    local _result = R.None")
local v503 = R.get(v500,R.num("1"))
local v504 = R.get(v500,R.num("2"))
local v505 = R.get(v500,R.num("3"))
local v506 = R.get(v500,R.num("4"))
local v507 = R.get(v500,R.num("5"))
if R.bin("==",v503,"while") then
R.call(P["push_back"],v502,R.bin("+",R.bin("+","    while ",R.call(v256,v504,v501))," do"))
R.call(v257,v502,v507,R.num("2"),v501)
R.call(P["push_back"],v502,"    end")
elseif R.bin("==",v503,"loop") then
R.call(P["push_back"],v502,"    while true do")
R.call(v257,v502,v507,R.num("2"),v501)
R.call(P["push_back"],v502,"    end")
else
local v508 = R.call(v256,v506,v501)
if R.bin("==",v503,"efor") then
v508 = R.assign(v508,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v508),")"))
end
R.call(P["push_back"],v502,R.bin("+",R.bin("+","    for _item in R.iter(",v508),") do"))
local v509 = R.list()
local v510 = R.call(v265,v505,"_item",v509,v501)
local v511 = R.get(v510,R.num("0"))
local v512 = R.get(v510,R.num("1"))
if R.bin("!=",v511,"true") then
R.call(P["push_back"],v502,R.bin("+",R.bin("+","        if ",v511)," then"))
for v513 in R.iter(v512) do
if true then
local v514 = v513

R.call(P["push_back"],v502,R.bin("+","            ",v514))
end end
R.call(v257,v502,v507,R.num("3"),v501)
R.call(P["push_back"],v502,"        end")
else
for v515 in R.iter(v512) do
if true then
local v516 = v515

R.call(P["push_back"],v502,R.bin("+","        ",v516))
end end
R.call(v257,v502,v507,R.num("2"),v501)
end
R.call(P["push_back"],v502,"    end")
end
R.call(P["push_back"],v502,"    do return _result end")
R.call(P["push_back"],v502,"end)()")
do return R.call(P["join"],v502,"\n") end

end
return R.None
end end
error("no matching clause for cg_loop_expr") end)
v235["cg_loop_expr"] = v262
v263 = R.fn("seen_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"seen","name"},false,false) then
local v517 = R.patternArg(A,K,0,"seen")
local v518 = R.patternArg(A,K,1,"name")

do
for v519 in R.iter(v517) do
if true then
local v520 = v519

if R.bin("==",R.get(v520,R.num("0")),v518) then
do return R.get(v520,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for seen_find") end)
v235["seen_find"] = v263
v264 = R.fn("pat_arg_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v521 = R.patternArg(A,K,0,"pat")

do
if R.bin("==",R.get(v521,R.num("0")),"pvar") then
do return R.call(v248,R.get(v521,R.num("1"))) end
end
do return "false" end

end
return R.None
end end
error("no matching clause for pat_arg_name") end)
v235["pat_arg_name"] = v264
v265 = R.fn("pat_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","val","seen","ctx"},false,false) then
local v522 = R.patternArg(A,K,0,"pat")
local v523 = R.patternArg(A,K,1,"val")
local v524 = R.patternArg(A,K,2,"seen")
local v525 = R.patternArg(A,K,3,"ctx")

do
local v526 = R.get(v522,R.num("0"))
if R.bin("==",v526,"pwild") then
do return R.list("true",R.list()) end
end
if R.bin("==",v526,"pvar") then
local v527 = R.get(v522,R.num("1"))
local v528 = R.call(v263,v524,v527)
if R.bin("!=",v528,"") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v523),", "),v528),")"),R.list()) end
end
R.call(P["push_back"],v524,R.list(v527,v523))
do return R.list("true",R.list(R.bin("+",R.bin("+",R.bin("+","local v_",v527)," = "),v523))) end
end
if R.bin("==",v526,"plit") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v523),", "),R.call(v256,R.get(v522,R.num("1")),v525)),")"),R.list()) end
end
if R.bin("==",v526,"plist") then
local v529 = R.get(v522,R.num("1"))
local v530 = R.get(v522,R.num("2"))
local v531 = R.list()
local v532 = R.list()
if R.bin(">",R.call(P["len"],v530),R.num("0")) then
R.call(P["push_back"],v531,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternList(",v523),", "),R.call(R["str"],R.call(P["len"],v529))),")"))
else
R.call(P["push_back"],v531,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v523),", "),R.call(v248,"List")),", "),R.call(R["str"],R.call(P["len"],v529))),")"))
end
R.call(P["push_back"],v531,R.bin("+",R.bin("+","R.patternShape(",v523),", false)"))
local v533 = R.num("0")
for v534 in R.iter(v529) do
if true then
local v535 = v534

local v536 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v523),", "),R.call(R["str"],v533)),")")
local v537 = R.call(v265,v535,v536,v524,v525)
if R.bin("!=",R.get(v537,R.num("0")),"true") then
R.call(P["push_back"],v531,R.get(v537,R.num("0")))
end
for v538 in R.iter(R.get(v537,R.num("1"))) do
if true then
local v539 = v538

R.call(P["push_back"],v532,v539)
end end
v533 = R.assign(v533,R.bin("+",v533,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v530),R.num("0")) then
local v540 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternRest(",v523),", "),R.call(R["str"],R.call(P["len"],v529))),")")
local v541 = R.call(v265,R.get(v530,R.num("0")),v540,v524,v525)
if R.bin("!=",R.get(v541,R.num("0")),"true") then
R.call(P["push_back"],v531,R.get(v541,R.num("0")))
end
for v542 in R.iter(R.get(v541,R.num("1"))) do
if true then
local v543 = v542

R.call(P["push_back"],v532,v543)
end end
end
do return R.list(R.call(P["join"],v531," and "),v532) end
end
if (R.bin("==",v526,"ptag") or R.bin("==",v526,"ptuple")) then
local v544 = "Tuple"
local v545 = false
if R.bin("==",v526,"ptag") then
v544 = R.assign(v544,R.get(v522,R.num("1")))
v545 = R.assign(v545,true)
end
local v546 = R.get(v522,R.num("1"))
if R.bin("==",v526,"ptag") then
v546 = R.assign(v546,R.get(v522,R.num("2")))
end
local v547 = R.list()
local v548 = R.list()
R.call(P["push_back"],v547,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v523),", "),R.call(v248,v544)),", "),R.call(R["str"],R.call(P["len"],v546))),")"))
if v545 then
R.call(P["push_back"],v547,R.bin("+",R.bin("+","R.patternShape(",v523),", true)"))
else
R.call(P["push_back"],v547,R.bin("+",R.bin("+","R.patternShape(",v523),", false)"))
end
local v549 = R.num("0")
for v550 in R.iter(v546) do
if true then
local v551 = v550

local v552 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v523),", "),R.call(R["str"],v549)),")")
local v553 = R.call(v265,v551,v552,v524,v525)
if R.bin("!=",R.get(v553,R.num("0")),"true") then
R.call(P["push_back"],v547,R.get(v553,R.num("0")))
end
for v554 in R.iter(R.get(v553,R.num("1"))) do
if true then
local v555 = v554

R.call(P["push_back"],v548,v555)
end end
v549 = R.assign(v549,R.bin("+",v549,R.num("1")))
end end
do return R.list(R.call(P["join"],v547," and "),v548) end
end
if R.bin("==",v526,"pmap") then
local v556 = R.get(v522,R.num("1"))
local v557 = R.get(v522,R.num("2"))
local v558 = R.get(v522,R.num("3"))
local v559 = R.list()
local v560 = R.list()
R.call(P["push_back"],v559,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternMap(",v523),", "),R.call(v248,v556)),")"))
local v561 = R.num("0")
while R.bin("<",v561,R.call(P["len"],v557)) do
local v562 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v523),", "),R.call(v256,R.get(v557,v561),v525)),")")
R.call(P["push_back"],v559,R.bin("+",v562," ~= nil"))
local v563 = R.call(v265,R.get(v558,v561),v562,v524,v525)
if R.bin("!=",R.get(v563,R.num("0")),"true") then
R.call(P["push_back"],v559,R.get(v563,R.num("0")))
end
for v564 in R.iter(R.get(v563,R.num("1"))) do
if true then
local v565 = v564

R.call(P["push_back"],v560,v565)
end end
v561 = R.assign(v561,R.bin("+",v561,R.num("1")))
end
do return R.list(R.call(P["join"],v559," and "),v560) end
end
do return R.list("true",R.list()) end

end
return R.None
end end
error("no matching clause for pat_code") end)
v235["pat_code"] = v265
v266 = R.fn("cg_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","clause","level","ctx"},false,false) then
local v566 = R.patternArg(A,K,0,"lines")
local v567 = R.patternArg(A,K,1,"clause")
local v568 = R.patternArg(A,K,2,"level")
local v569 = R.patternArg(A,K,3,"ctx")

do
local v570 = R.get(v567,R.num("0"))
local v571 = R.get(v567,R.num("2"))
local v572 = R.get(v567,R.num("3"))
local v573 = R.list()
for v574 in R.iter(v570) do
if true then
local v575 = v574

R.call(P["push_back"],v573,R.call(v264,v575))
end end
local v576 = R.bin("+",R.bin("+","{",R.call(P["join"],v573,", ")),"}")
local v577 = R.list()
local v578 = R.list()
local v579 = R.list()
R.call(P["push_back"],v577,R.bin("+",R.bin("+","R.patternArgs(A,K,",v576),",false,false)"))
local v580 = R.num("0")
for v581 in R.iter(v570) do
if true then
local v582 = v581

local v583 = R.call(v264,v582)
local v584 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v580)),", "),v583),")")
local v585 = R.call(v265,v582,v584,v579,v569)
if R.bin("!=",R.get(v585,R.num("0")),"true") then
R.call(P["push_back"],v577,R.get(v585,R.num("0")))
end
for v586 in R.iter(R.get(v585,R.num("1"))) do
if true then
local v587 = v586

R.call(P["push_back"],v578,v587)
end end
v580 = R.assign(v580,R.bin("+",v580,R.num("1")))
end end
local v588 = R.call(v252,v568)
local v589 = R.call(v252,R.bin("+",v568,R.num("1")))
local v590 = R.call(v252,R.bin("+",v568,R.num("2")))
R.call(P["push_back"],v566,R.bin("+",v588,"do"))
R.call(P["push_back"],v566,R.bin("+",v589,"local G={}"))
R.call(P["push_back"],v566,R.bin("+",R.bin("+",R.bin("+",v589,"if "),R.call(P["join"],v577," and "))," then"))
for v591 in R.iter(v578) do
if true then
local v592 = v591

R.call(P["push_back"],v566,R.bin("+",v590,v592))
end end
if R.bin(">",R.call(P["len"],v571),R.num("0")) then
R.call(P["push_back"],v566,R.bin("+",R.bin("+",R.bin("+",v590,"if "),R.call(v256,R.get(v571,R.num("0")),v569))," then"))
R.call(v257,v566,v572,R.bin("+",v568,R.num("3")),v569)
R.call(P["push_back"],v566,R.bin("+",R.call(v252,R.bin("+",v568,R.num("3"))),"do return R.None end"))
R.call(P["push_back"],v566,R.bin("+",v590,"end"))
else
R.call(v257,v566,v572,R.bin("+",v568,R.num("2")),v569)
R.call(P["push_back"],v566,R.bin("+",v590,"do return R.None end"))
end
R.call(P["push_back"],v566,R.bin("+",v589,"end"))
R.call(P["push_back"],v566,R.bin("+",v588,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_clause") end)
v235["cg_clause"] = v266
v267 = R.fn("cg_wrappers",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","name","clause","level","ctx"},false,false) then
local v593 = R.patternArg(A,K,0,"lines")
local v594 = R.patternArg(A,K,1,"name")
local v595 = R.patternArg(A,K,2,"clause")
local v596 = R.patternArg(A,K,3,"level")
local v597 = R.patternArg(A,K,4,"ctx")

do
local v598 = R.get(v595,R.num("0"))
local v599 = R.get(v595,R.num("1"))
local v600 = R.call(P["len"],v598)
local v601 = R.neg(R.num("1"))
local v602 = R.num("0")
while R.bin("<",v602,v600) do
if (R.bin(">",R.call(P["len"],R.get(v599,v602)),R.num("0")) and R.bin("<",v601,R.num("0"))) then
v601 = R.assign(v601,v602)
end
v602 = R.assign(v602,R.bin("+",v602,R.num("1")))
end
if R.bin("<",v601,R.num("0")) then
do return R["None"] end
end
local v603 = v601
while R.bin("<",v603,v600) do
local v604 = R.list()
local v605 = R.num("0")
while R.bin("<",v605,v603) do
R.call(P["push_back"],v604,R.call(v264,R.get(v598,v605)))
v605 = R.assign(v605,R.bin("+",v605,R.num("1")))
end
local v606 = R.bin("+",R.bin("+","{",R.call(P["join"],v604,", ")),"}")
local v607 = R.list()
local v608 = R.list()
local v609 = R.list()
R.call(P["push_back"],v607,R.bin("+",R.bin("+","R.patternArgs(A,K,",v606),",false,false)"))
v605 = R.assign(v605,R.num("0"))
while R.bin("<",v605,v603) do
local v610 = R.call(v264,R.get(v598,v605))
local v611 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v605)),", "),v610),")")
local v612 = R.call(v265,R.get(v598,v605),v611,v609,v597)
if R.bin("!=",R.get(v612,R.num("0")),"true") then
R.call(P["push_back"],v607,R.get(v612,R.num("0")))
end
for v613 in R.iter(R.get(v612,R.num("1"))) do
if true then
local v614 = v613

R.call(P["push_back"],v608,v614)
end end
v605 = R.assign(v605,R.bin("+",v605,R.num("1")))
end
local v615 = R.call(v252,v596)
local v616 = R.call(v252,R.bin("+",v596,R.num("1")))
local v617 = R.call(v252,R.bin("+",v596,R.num("2")))
R.call(P["push_back"],v593,R.bin("+",v615,"do"))
R.call(P["push_back"],v593,R.bin("+",v616,"local G={}"))
R.call(P["push_back"],v593,R.bin("+",R.bin("+",R.bin("+",v616,"if "),R.call(P["join"],v607," and "))," then"))
for v618 in R.iter(v608) do
if true then
local v619 = v618

R.call(P["push_back"],v593,R.bin("+",v617,v619))
end end
local v620 = R.list()
v605 = R.assign(v605,R.num("0"))
while R.bin("<",v605,v603) do
local v621 = R.call(v264,R.get(v598,v605))
R.call(P["push_back"],v620,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v605)),", "),v621),")"))
v605 = R.assign(v605,R.bin("+",v605,R.num("1")))
end
local v622 = v603
while R.bin("<",v622,v600) do
local v623 = R.get(v598,v622)
if R.bin("!=",R.get(v623,R.num("0")),"pvar") then
R.call(v47["fail"],"default parameter must be a simple name")
end
local v624 = R.get(v623,R.num("1"))
local v625 = R.call(v256,R.get(R.get(v599,v622),R.num("0")),v597)
R.call(P["push_back"],v593,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v617,"local v_"),v624)," = "),v625))
R.call(P["push_back"],v620,R.bin("+","v_",v624))
v622 = R.assign(v622,R.bin("+",v622,R.num("1")))
end
local v626 = R.bin("+","R.call(",v594)
if R.bin(">",R.call(P["len"],v620),R.num("0")) then
v626 = R.assign(v626,R.bin("+",R.bin("+",v626,", "),R.call(P["join"],v620,", ")))
end
v626 = R.assign(v626,R.bin("+",v626,")"))
R.call(P["push_back"],v593,R.bin("+",R.bin("+",R.bin("+",v617,"do return "),v626)," end"))
R.call(P["push_back"],v593,R.bin("+",v616,"end"))
R.call(P["push_back"],v593,R.bin("+",v615,"end"))
v603 = R.assign(v603,R.bin("+",v603,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_wrappers") end)
v235["cg_wrappers"] = v267
v268 = R.fn("clause_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","clause"},false,false) then
local v627 = R.patternArg(A,K,0,"ctx")
local v628 = R.patternArg(A,K,1,"clause")

do
local v629 = R.list()
for v630 in R.iter(R.get(v628,R.num("0"))) do
if true then
local v631 = v630

R.call(v242,v631,v629)
end end
for v632 in R.iter(R.get(v628,R.num("1"))) do
if true then
local v633 = v632

if R.bin(">",R.call(P["len"],v633),R.num("0")) then
R.call(v243,R.get(v633,R.num("0")),v629)
end
end end
R.call(v244,R.get(v628,R.num("3")),v629)
do return R.call(v245,v627,v629) end

end
return R.None
end end
error("no matching clause for clause_ctx") end)
v235["clause_ctx"] = v268
v269 = R.fn("cg_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","prefix","ctx"},false,false) then
local v634 = R.patternArg(A,K,0,"lines")
local v635 = R.patternArg(A,K,1,"node")
local v636 = R.patternArg(A,K,2,"prefix")
local v637 = R.patternArg(A,K,3,"ctx")

do
local v638 = R.get(v635,R.num("1"))
local v639 = R.get(v635,R.num("2"))
local v640 = R.bin("+",v636,v638)
R.call(P["push_back"],v634,R.bin("+",R.bin("+","function ",v640),"(...) local A,K=R.args(...)"))
for v641 in R.iter(v639) do
if true then
local v642 = v641

local v643 = R.call(v268,v637,v642)
R.call(v266,v634,v642,R.num("1"),v643)
end end
for v644 in R.iter(v639) do
if true then
local v645 = v644

local v646 = R.call(v268,v637,v645)
R.call(v267,v634,v640,v645,R.num("1"),v646)
end end
R.call(P["push_back"],v634,R.bin("+",R.bin("+","    error(",R.call(v248,R.bin("+","no matching clause for ",v638))),")"))
R.call(P["push_back"],v634,"end")
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun") end)
v235["cg_fun"] = v269
v270 = R.fn("gen_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","ctx"},false,false) then
local v647 = R.patternArg(A,K,0,"stmts")
local v648 = R.patternArg(A,K,1,"ctx")

do
R.set(v648,R.num("0"),R.list())
for v649 in R.iter(v647) do
if true then
local v650 = v649

if R.bin("==",R.get(v650,R.num("0")),"fun") then
R.call(P["push_back"],R.get(v648,R.num("0")),R.get(v650,R.num("1")))
end
end end
local v651 = R.list()
for v652 in R.iter(R.get(v648,R.num("3"))) do
if true then
local v653 = v652

local v654 = R.get(v653,R.num("0"))
local v655 = R.get(v653,R.num("1"))
R.set(v648,R.num("4"),R.list())
R.set(v648,R.num("5"),R.list())
R.call(v244,v655,R.get(v648,R.num("5")))
for v656 in R.iter(v655) do
if true then
local v657 = v656

if R.bin("==",R.get(v657,R.num("0")),"fun") then
R.call(P["push_back"],R.get(v648,R.num("4")),R.list(R.get(v657,R.num("1")),R.bin("+",R.bin("+",R.bin("+","simp_",v654),"__"),R.get(v657,R.num("1")))))
end
end end
for v658 in R.iter(v655) do
if true then
local v659 = v658

if R.bin("==",R.get(v659,R.num("0")),"fun") then
R.call(v269,v651,v659,R.bin("+",R.bin("+","simp_",v654),"__"),v648)
end
end end
R.set(v648,R.num("4"),R.list())
end end
R.set(v648,R.num("5"),R.list())
R.call(v244,v647,R.get(v648,R.num("5")))
for v660 in R.iter(v647) do
if true then
local v661 = v660

if R.bin("==",R.get(v661,R.num("0")),"fun") then
R.call(v269,v651,v661,"simp_",v648)
else
R.call(v258,v651,v661,R.num("0"),v648)
end
end end
do return R.call(P["join"],v651,"\n") end

end
return R.None
end end
error("no matching clause for gen_program") end)
v235["gen_program"] = v270
local v662 = {__module=true}
local v663
local v664
local v665
local v666
local v667
v663 = R.fn("module_loaded",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v668 = R.patternArg(A,K,0,"root")
local v669 = R.patternArg(A,K,1,"ctx")

do
for v670 in R.iter(R.get(v669,R.num("3"))) do
if true then
local v671 = v670

if R.bin("==",R.get(v671,R.num("0")),v668) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loaded") end)
v662["module_loaded"] = v663
v664 = R.fn("module_function_names",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v672 = R.patternArg(A,K,0,"root")
local v673 = R.patternArg(A,K,1,"ctx")

do
for v674 in R.iter(R.get(v673,R.num("2"))) do
if true then
local v675 = v674

if R.bin("==",R.get(v675,R.num("0")),v672) then
do return R.get(v675,R.num("1")) end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for module_function_names") end)
v662["module_function_names"] = v664
v665 = R.fn("add_import",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","member","ctx"},false,false) then
local v676 = R.patternArg(A,K,0,"root")
local v677 = R.patternArg(A,K,1,"member")
local v678 = R.patternArg(A,K,2,"ctx")

do
local v679 = R.call(v664,v676,v678)
if (not R.call(v235["in_list"],v679,v677)) then
R.call(v47["fail"],R.bin("+",R.bin("+",R.bin("+","unknown module member ",v676),"."),v677))
end
R.call(P["push_back"],R.get(v678,R.num("1")),R.list(v677,R.bin("+",R.bin("+",R.bin("+","simp_",v676),"__"),v677)))
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_import") end)
v662["add_import"] = v665
v666 = R.fn("load_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir","ctx"},false,false) then
local v680 = R.patternArg(A,K,0,"root")
local v681 = R.patternArg(A,K,1,"dir")
local v682 = R.patternArg(A,K,2,"ctx")

do
if R.call(v663,v680,v682) then
do return R["None"] end
end
local v683 = R.bin("+",R.bin("+",R.bin("+",v681,"/"),v680),".simp")
local v684 = R.call(P["unwrap"],R.call(P["read_file"],v683))
local v685 = R.call(v1["lex"],v684)
local v686 = R.list(v685,R.num("0"),false)
local v687 = R.call(v47["parse_program"],v686)
local v688 = R.list()
for v689 in R.iter(v687) do
if true then
local v690 = v689

if R.bin("==",R.get(v690,R.num("0")),"fun") then
R.call(P["push_back"],v688,R.get(v690,R.num("1")))
end
end end
R.call(P["push_back"],R.get(v682,R.num("3")),R.list(v680,v687))
R.call(P["push_back"],R.get(v682,R.num("2")),R.list(v680,v688))
R.call(v667,v687,v681,v682)
do return R["None"] end

end
return R.None
end end
error("no matching clause for load_module") end)
v662["load_module"] = v666
v667 = R.fn("resolve_uses",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx"},false,false) then
local v691 = R.patternArg(A,K,0,"stmts")
local v692 = R.patternArg(A,K,1,"dir")
local v693 = R.patternArg(A,K,2,"ctx")

do
for v694 in R.iter(v691) do
if true then
local v695 = v694

if R.bin("==",R.get(v695,R.num("0")),"use") then
local v696 = R.get(v695,R.num("1"))
local v697 = R.get(v695,R.num("2"))
local v698 = R.get(v695,R.num("3"))
R.call(v666,v696,v692,v693)
if R.bin("==",v697,"all") then
local v699 = R.call(v664,v696,v693)
for v700 in R.iter(v699) do
if true then
local v701 = v700

R.call(P["push_back"],R.get(v693,R.num("1")),R.list(v701,R.bin("+",R.bin("+",R.bin("+","simp_",v696),"__"),v701)))
end end
elseif (R.bin("==",v697,"group") or R.bin("==",v697,"member")) then
for v702 in R.iter(v698) do
if true then
local v703 = v702

R.call(v665,v696,v703,v693)
end end
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses") end)
v662["resolve_uses"] = v667
local v704 = {__module=true}
local v705
v705 = R.fn("runtime_bundle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","local R = {}\ndo\nlocal unpack = table.unpack or unpack\nlocal function pack(...) return {n = select('#', ...), ...} end\nlocal atoms = {}\nfunction R.atom(name)\n    if not atoms[name] then atoms[name] = {kind='Atom', name=name} end\n    return atoms[name]\nend\nfunction R.list(...) return {kind='List', ...} end\nfunction R.tuple(...) return {kind='Tuple', ...} end\nR.None = {kind='None', tag=true}\nfunction R.tag(name, ...)\n    if name == 'None' and select('#', ...) == 0 then return R.None end\n    return {kind=name, tag=true, ...}\nend\nfunction R.Ok(...) return R.tag('Ok', ...) end\nfunction R.Err(...) return R.tag('Err', ...) end\nfunction R.Some(...) return R.tag('Some', ...) end\n\n-- Numeric hooks are installed by the next chunk, not at runtime initialization.\nlocal function numeric(v) return R.numeric and R.numeric(v) or type(v)=='number' end\nlocal function less(a,b)\n    if R.compare and numeric(a) and numeric(b) then return R.compare(a,b)<0 end\n    return a<b\nend\nlocal function add(a,b)\n    if R.arith and numeric(a) and numeric(b) then return R.arith('+',a,b) end\n    return a+b\nend\nlocal function key(k)\n    if numeric(k) then return 'n' .. (R.numberKey and R.numberKey(k) or tostring(k)) end\n    if type(k)=='string' then return 's' .. k end\n    return k\nend\nlocal function index(i)\n    if type(i) ~= 'number' and numeric(i) then i = tonumber(R.numberKey(i)) end\n    assert(type(i)=='number' and i >= 0 and i % 1 == 0, 'expected nonnegative integer index')\n    return i\nend\n-- Keep index arithmetic separate: clx otherwise evaluates it for nonnumeric map keys.\nfunction R.offset(k) return index(k)+1 end\nfunction R.map(name, flat)\n    if type(name) ~= 'string' then return R.transform(name, flat) end\n    local m = {kind=name=='' and 'Map' or name, entries={}, order={}}\n    assert(#flat % 2 == 0, 'expected key/value pairs')\n    for i=1,#flat,2 do R.set(m, flat[i], flat[i+1]) end\n    return m\nend\nfunction R.get(o, k)\n    if type(o)=='string' then\n        local i = R.offset(k)\n        if i <= #o then return o:sub(i,i) end\n        return nil\n    end\n    if o.entries then\n        local e = o.entries[key(k)]\n        if e then return e.value end\n        return nil\n    end\n    if numeric(k) then return o[R.offset(k)] end\n    return o[k]\nend\nfunction R.set(o, k, v)\n    assert(v ~= nil, 'use None instead of nil')\n    if o.entries then\n        local id = key(k)\n        local e = o.entries[id]\n        if not e then\n            e = {key=k}\n            o.entries[id], o.order[#o.order+1] = e, e\n        end\n        e.value = v\n    else\n        local i = R.offset(k)\n        assert(o.kind=='List' and i <= #o, 'invalid list assignment')\n        o[i] = v\n    end\n    return v\nend\nfunction R.len(o) return type(o)=='table' and o.order and #o.order or #o end\nR.size = R.len\nfunction R.empty(o) return R.len(o)==0 end\nfunction R.is(o, kind, n)\n    return type(o)=='table' and o.kind==kind and (n==nil or R.len(o)==n)\nend\nlocal function equal(a,b,seen)\n    if rawequal(a,b) then return true end\n    if numeric(a) or numeric(b) then return numeric(a) and numeric(b) and key(a)==key(b) end\n    if type(a)~='table' or type(b)~='table' or not a.kind or a.kind~=b.kind then return false end\n    if a.tag~=b.tag or (not a.entries)~=(not b.entries) then return false end\n    if not (a.entries or a.tag or a.kind=='List' or a.kind=='Tuple') then return false end\n    if R.len(a)~=R.len(b) then return false end\n    if seen[a] and seen[a][b] then return true end\n    seen[a] = seen[a] or {}\n    seen[a][b] = true\n    if a.entries then\n        for id,e in pairs(a.entries) do\n            if not b.entries[id] or not equal(e.value,b.entries[id].value,seen) then return false end\n        end\n    else\n        for i=1,#a do if not equal(a[i],b[i],seen) then return false end end\n    end\n    return true\nend\nfunction R.eq(a,b) return equal(a,b,{}) end\nlocal function render(v,active)\n    if numeric(v) then return R.numberKey(v) end\n    if type(v)~='table' or not v.kind then return tostring(v) end\n    if active[v] then return '...' end\n    active[v] = true\n    local parts, left, right = {}, '(', ')'\n    if v.entries then\n        left, right = (v.kind=='Map' and '' or v.kind)..'{', '}'\n        for i,e in ipairs(v.order) do parts[i]=render(e.key,active)..': '..render(e.value,active) end\n    else\n        if v.tag then\n            left = v.kind..'('\n            if #v==0 then left,right=v.kind,'' end\n        elseif v.kind=='List' then left,right='[',']'\n        elseif v.kind=='Atom' then left,right='@'..v.name,''\n        elseif v.kind~='Tuple' then left,right='<'..v.kind..'>','' end\n        for i=1,#v do parts[i]=render(v[i],active) end\n    end\n    active[v]=nil\n    return left..table.concat(parts,', ')..right\nend\nfunction R.str(v) return render(v,{}) end\nfunction R.print(...)\n    local out = {}\n    for i=1,select('#',...) do out[i]=R.str(select(i,...)) end\n    print(table.concat(out,' '))\nend\n\nlocal tasks,current={},nil\nfunction R.generator(fn)\n    -- Capture a stable frame, not a parameter slot reused by clx on suspension.\n    local state={fn=fn}\n    local co = coroutine.create(function() state.fn(coroutine.yield) end)\n    return {kind='Generator', nextValue=function()\n        if coroutine.status(co)=='dead' then return nil end\n        while true do\n            local ok,v = coroutine.resume(co)\n            if not ok then error(v,0) end\n            if coroutine.status(co)=='dead' then return nil end\n            if not (current and current.wait) then return v end\n            -- Forward scheduler suspension through nested generator frames.\n            coroutine.yield()\n        end\n    end}\nend\nfunction R.iter(o)\n    if type(o)=='function' then return o end\n    if type(o)=='string' then return o:gmatch('.') end\n    if o.nextValue then return o.nextValue end\n    local i=0\n    return function()\n        i=i+1\n        if o.entries then\n            local e=o.order[i]\n            if e then return R.tuple(e.key,e.value) end\n            return nil\n        end\n        return o[i]\n    end\nend\nfunction R.enumerate(o,start)\n    return R.generator(function(emit)\n        local i=start or 0\n        for x in R.iter(o) do emit(R.tuple(i,x)); i=i+1 end\n    end)\nend\nfunction R.range(first,last,step)\n    if last==nil then first,last=0,first end\n    step=step or 1\n    assert(not R.eq(step,0),'zero range step')\n    return R.generator(function(emit)\n        local i, up=first,less(0,step)\n        while (up and less(i,last)) or (not up and less(last,i)) do\n            emit(i)\n            i=add(i,step)\n        end\n    end)\nend\nfunction R.collect(o)\n    local a=R.list()\n    for x in R.iter(o) do a[#a+1]=x end\n    return a\nend\nfunction R.transform(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then return R.Some(f(o[1])) end\n    if R.is(o,'Ok',1) then return R.Ok(f(o[1])) end\n    if R.is(o,'Err',1) then return o end\n    local a=R.list()\n    for x in R.iter(o) do R.push_back(a,f(x)) end\n    return a\nend\nfunction R.filter(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then if f(o[1]) then return o end return R.None end\n    local a=R.list()\n    for x in R.iter(o) do if f(x) then a[#a+1]=x end end\n    return a\nend\nfunction R.reduce(o,f,init)\n    local acc=init\n    for x in R.iter(o) do\n        if acc==nil then acc=x else acc=f(acc,x) end\n    end\n    return acc\nend\nfunction R.fold(o,init,f) return R.reduce(o,f,init) end\nfunction R.for_each(o,f) for x in R.iter(o) do f(x) end end\nR.foreach=R.for_each\nfunction R.any(o,f) for x in R.iter(o) do if f(x) then return true end end return false end\nfunction R.all(o,f) for x in R.iter(o) do if not f(x) then return false end end return true end\nfunction R.sum(o) return R.reduce(o,add,0) end\nfunction R.zip(a,b)\n    if a==R.None or R.is(a,'Some',1) or b==R.None or R.is(b,'Some',1) then\n        if R.is(a,'Some',1) and R.is(b,'Some',1) then return R.Some(R.tuple(a[1],b[1])) end\n        return R.None\n    end\n    local nextB=R.iter(b)\n    local out=R.list()\n    for x in R.iter(a) do\n        local y=nextB()\n        if y==nil then break end\n        out[#out+1]=R.tuple(x,y)\n    end\n    return out\nend\nfunction R.keys(m) return R.transform(m,function(p) return p[1] end) end\nfunction R.values(m) return R.transform(m,function(p) return p[2] end) end\n\n-- Vector capacity is a logical high-water mark; Lua manages physical storage.\nlocal function bound(a,i)\n    i=index(i)\n    assert(i<=#a,'index out of bounds')\n    return i\nend\nfunction R.at(a,i)\n    local v=R.get(a,i)\n    assert(v~=nil,'index out of bounds')\n    return v\nend\nfunction R.front(a) return R.at(a,0) end\nfunction R.back(a) return R.at(a,#a-1) end\nfunction R.capacity(a) return math.max(#a,a.cap or 0) end\nfunction R.reserve(a,n) a.cap=math.max(R.capacity(a),index(n)); return a end\nfunction R.shrink_to_fit(a) a.cap=#a; return a end\nfunction R.insert(a,i,v)\n    assert(v~=nil,'cannot insert nil')\n    table.insert(a,bound(a,i)+1,v)\n    return a\nend\nfunction R.push_back(a,v) return R.insert(a,#a,v) end\nfunction R.push_front(a,v) return R.insert(a,0,v) end\nR.push,R.append,R.emplace_back=R.push_back,R.push_back,R.push_back\nfunction R.remove(a,i)\n    R.reserve(a,#a)\n    R.at(a,i)\n    return table.remove(a,index(i)+1)\nend\nfunction R.pop_back(a) return R.remove(a,#a-1) end\nfunction R.pop_front(a) return R.remove(a,0) end\nR.pop=R.pop_back\nfunction R.erase(a,i,j)\n    if a.entries then\n        local id=key(i)\n        for p,e in ipairs(a.order) do\n            if e==a.entries[id] then table.remove(a.order,p); a.entries[id]=nil; break end\n        end\n        return a\n    end\n    i=bound(a,i)\n    j=bound(a,j or i+1)\n    assert(j>=i,'reversed erase range')\n    R.reserve(a,#a)\n    for p=i+1,#a do a[p]=a[p+j-i] end\n    return a\nend\nfunction R.clear(a)\n    if a.entries then a.entries,a.order={},{}; return a end\n    return R.erase(a,0,#a)\nend\nfunction R.resize(a,n,v)\n    n=index(n)\n    if n<#a then return R.erase(a,n,#a) end\n    if v==nil then v=R.None end\n    for i=#a+1,n do a[i]=v end\n    return a\nend\nfunction R.extend(a,b)\n    if a==b then b=R.collect(b) end\n    for x in R.iter(b) do a[#a+1]=x end\n    return a\nend\nfunction R.assign(a,b,v)\n    if a==b then return a end\n    R.clear(a)\n    if numeric(b) then return R.resize(a,b,v) end\n    return R.extend(a,b)\nend\nfunction R.slice(a,i,j)\n    if type(a)=='string' then\n        local n=#a\n        i=index(i or 0); j=index(j or n)\n        assert(j<=n,'string slice out of bounds')\n        assert(j>=i,'reversed string slice range')\n        return a:sub(i+1,j)\n    end\n    local out=R.list()\n    for p=bound(a,i or 0)+1,bound(a,j or #a) do out[#out+1]=a[p] end\n    return out\nend\nfunction R.swap(a,i,j)\n    if j==nil then\n        local tmp=R.collect(a)\n        R.assign(a,i); R.assign(i,tmp)\n    else\n        local x,y=R.at(a,i),R.at(a,j)\n        R.set(a,i,y); R.set(a,j,x)\n    end\n    return a\nend\nfunction R.reverse(a)\n    for i=1,math.floor(#a/2) do local j=#a-i+1; a[i],a[j]=a[j],a[i] end\n    return a\nend\nfunction R.sort(a,f)\n    if f then table.sort(a,function(x,y) return f(x,y) end) else table.sort(a,less) end\n    return a\nend\nfunction R.sorted(o,f) return R.sort(R.collect(o),f) end\nfunction R.find_if(o,f)\n    local i=0\n    for x in R.iter(o) do if f(x) then return i end; i=i+1 end\n    return -1\nend\nfunction R.find(o,v) return R.find_if(o,function(x) return R.eq(x,v) end) end\nfunction R.contains(o,v)\n    if type(o)=='string' then return type(v)=='string' and o:find(v,1,true)~=nil end\n    if type(o)=='table' and o.entries then return o.entries[key(v)]~=nil end\n    return R.find(o,v)~=-1\nend\nfunction R.count(o,v)\n    local n=0\n    for x in R.iter(o) do if R.eq(x,v) then n=n+1 end end\n    return n\nend\n\n-- FIFO queues with constant-time removal of losing select cases.\nlocal function push(q,node)\n    node.prev,node.owner=q.last,q\n    if q.last then q.last.next=node else q.first=node end\n    q.last=node\nend\nlocal function unlink(node)\n    local q=node.owner\n    if node.prev then node.prev.next=node.next else q.first=node.next end\n    if node.next then node.next.prev=node.prev else q.last=node.prev end\n    node.prev,node.next,node.owner=nil,nil,nil\nend\nlocal function cancel(w)\n    for _,node in ipairs(w) do unlink(node) end\nend\nlocal function register(w,q,i,v)\n    local node={waiter=w,i=i,value=v}\n    w[#w+1]=node\n    push(q,node)\nend\nlocal function wake(node,value,err)\n    local w=node.waiter\n    cancel(w)\n    w.i,w.value,w.err=node.i,value,err\n    if w.task then push(tasks,w.task) end\nend\nlocal function tick()\n    local t=tasks.first\n    unlink(t)\n    current=t\n    local result=pack(coroutine.resume(t.co))\n    current=nil\n    if coroutine.status(t.co)=='dead' then\n        t.result=result\n        while t.joiners.first do wake(t.joiners.first) end\n    elseif not t.wait then push(tasks,t) end\nend\nlocal function park(w)\n    if current then\n        -- Generator frames forward this suspension to the task coroutine.\n        current.wait=w\n        coroutine.yield()\n        current.wait=nil\n    else\n        while not w.i do\n            if not tasks.first then\n                cancel(w)\n                error('cooperative scheduler deadlock')\n            end\n            tick()\n        end\n    end\n    if w.err then error(w.err,0) end\n    return w.i,w.value\nend\nfunction R.spawn(fn,...)\n    local args=pack(...)\n    args.fn=fn\n    local t={kind='Task',joiners={},co=coroutine.create(function() return args.fn(unpack(args,1,args.n)) end)}\n    push(tasks,t)\n    return t\nend\nfunction R.join(t)\n    if not t.result then\n        local w={task=current}\n        register(w,t.joiners,1)\n        park(w)\n    end\n    local r=t.result\n    if not r[1] then error(r[2],0) end\n    return unpack(r,2,r.n)\nend\nfunction R.yield(...)\n    local co,main=coroutine.running()\n    if co and not main then return coroutine.yield(...) end\n    if tasks.first then tick() end\nend\nfunction R.channel(cap)\n    return {kind='Channel',limit=cap and index(cap) or math.huge,head=1,tail=0,queue={},send={},recv={}}\nend\nfunction R.chan(n) return R.channel(n or 0) end\nlocal function buffer(c,v)\n    c.tail=c.tail+1\n    c.queue[c.tail]=v\nend\nlocal function trySend(c,v)\n    assert(not c.closed,'closed channel')\n    if c.recv.first then wake(c.recv.first,v)\n    elseif c.tail-c.head+1<c.limit then buffer(c,v)\n    else return false end\n    return true\nend\nlocal function tryRecv(c)\n    local sender=c.send.first\n    if c.head<=c.tail then\n        local v=c.queue[c.head]\n        c.queue[c.head],c.head=nil,c.head+1\n        -- Reserve the freed slot before another sender can overtake this one.\n        if sender then buffer(c,sender.value); wake(sender) end\n        return true,v\n    end\n    if sender then wake(sender); return true,sender.value end\n    return c.closed,nil\nend\nfunction R.send(c,v)\n    assert(v~=nil,'cannot send nil')\n    if not trySend(c,v) then\n        local w={task=current}\n        register(w,c.send,1,v)\n        park(w)\n    end\nend\nfunction R.recv(c)\n    local ok,v=tryRecv(c)\n    if ok then return v end\n    local w={task=current}\n    register(w,c.recv,1)\n    local _,value=park(w)\n    return value\nend\nR.receive=R.recv\nfunction R.select(cases,hasDefault)\n    for _,case in ipairs(cases) do\n        assert(case[1]=='recv' or case[1]=='send','invalid select operation')\n        assert(case[2].kind=='Channel','expected channel')\n        assert(case[1]~='send' or case[3]~=nil,'cannot send nil')\n    end\n    -- Probe before registering so a select cannot rendezvous with itself.\n    for i,case in ipairs(cases) do\n        if case[1]=='recv' then\n            local ok,v=tryRecv(case[2])\n            if ok then return i,v end\n        elseif trySend(case[2],case[3]) then return i,nil end\n    end\n    if hasDefault then return 0,nil end\n    local w={task=current}\n    for i,case in ipairs(cases) do register(w,case[2][case[1]],i,case[3]) end\n    return park(w)\nend\nfunction R.close(c)\n    c.closed=true\n    while c.recv.first do wake(c.recv.first) end\n    while c.send.first do wake(c.send.first,nil,'closed channel') end\nend\n\nlocal ffi\nlocal function native()\n    if not ffi then\n        local ok,mod=pcall(require,'ffi')\n        assert(ok,'C interop requires LuaJIT ffi')\n        ffi=mod\n    end\n    return ffi\nend\nfunction R.cdef(decl) return native().cdef(decl) end\nfunction R.loadlib(name) return native().load(name) end\nfunction R.cstr(ptr) return native().string(ptr) end\n-- FFI returns 64-bit integers as cdata. Convert them to Simp numbers.\nfunction R.cvalue(v)\n    if type(v)~='cdata' then return v end\n    local s=tostring(v)\n    local digits=s:match('^(-?%d+)LL$') or s:match('^(-?%d+)ULL$')\n    if digits then return R.num(digits) end\n    return v\nend\n-- C takes machine numbers: convert arbitrary-precision values at the boundary.\nlocal function cplain(v)\n    if type(v)=='table' and R.numeric(v) then return tonumber(R.numberKey(v)) end\n    return v\nend\nfunction R.cargs(...)\n    local n=select('#',...)\n    local a={}\n    for i=1,n do a[i]=cplain((select(i,...))) end\n    return unpack(a,1,n)\nend\nR.C=setmetatable({}, {\n    __index=function(_,name) return function(...) return R.cvalue(native().C[name](R.cargs(...))) end end,\n    __call=function(_,name,...) return R.cvalue(native().C[name](R.cargs(...))) end\n})\nend\n\n-- Embedded after local R = {}. Magnitudes are unsigned decimal strings;\n-- scale counts fractional places. Keep native results short enough that\n-- LuaJIT's default tostring never rounds them or switches to exponent form.\ndo\n    local mt = {}\n    local function trim(s)\n        local i = s:find('[^0]')\n        return i and s:sub(i) or '0'\n    end\n\n    local function pad(s, n)\n        if s == '0' or n == 0 then return s end\n        return s .. string.rep('0', n)\n    end\n\n    local function make(sign, digits, scale)\n        digits = trim(digits)\n        if digits == '0' then return 0 end\n        if scale < 0 then\n            digits, scale = pad(digits, -scale), 0\n        elseif scale > 0 then\n            local last = #digits\n            while scale > 0 and digits:byte(last) == 48 do\n                last, scale = last - 1, scale - 1\n            end\n            digits = digits:sub(1, last)\n        end\n        if scale == 0 and #digits <= 14 then return sign * tonumber(digits) end\n        return setmetatable({sign = sign, digits = digits, scale = scale}, mt)\n    end\n\n    function R.num(s)\n        if type(s) ~= 'string' then error('expected numeric string') end\n        local body, exp = s:match('^([+-]?[%d.]+)[eE]([+-]?%d+)$')\n        local prefix, whole, frac = (body or s):match('^([+-]?)(%d*)%.?(%d*)$')\n        if not prefix or whole .. frac == '' then error('invalid number: ' .. s) end\n        exp = tonumber(exp or '0')\n        if exp < -1000000 or exp > 1000000 then error('decimal exponent out of range') end\n        return make(prefix == '-' and -1 or 1, whole .. frac, #frac - exp)\n    end\n\n    function R.numeric(v)\n        if type(v) == 'number' then return v > -math.huge and v < math.huge end\n        return type(v) == 'table' and getmetatable(v) == mt\n    end\n\n    local function parts(v)\n        if not R.numeric(v) then error('expected finite number') end\n        if type(v) == 'table' then return v.sign, v.digits, v.scale end\n        if v == 0 then return 1, '0', 0 end\n        if v % 1 ~= 0 then return parts(R.num(tostring(v))) end\n        local s = math.type and math.type(v) == 'integer' and tostring(v) or string.format('%.0f', v)\n        if v < 0 then return -1, s:sub(2), 0 end\n        return 1, s, 0\n    end\n\n    function R.numberKey(v)\n        local sign, d, k = parts(v)\n        if k >= #d then\n            d = '0.' .. string.rep('0', k - #d) .. d\n        elseif k > 0 then\n            d = d:sub(1, #d-k) .. '.' .. d:sub(#d-k+1)\n        end\n        return (sign < 0 and '-' or '') .. d\n    end\n\n    local function cmp(a, b)\n        if #a ~= #b then return #a < #b and -1 or 1 end\n        if a == b then return 0 end\n        return a < b and -1 or 1\n    end\n\n    local function align(a, i, b, j)\n        local k = math.max(i, j)\n        return pad(a, k-i), pad(b, k-j), k\n    end\n\n    function R.compare(x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if s ~= t then return s end\n        return s * cmp(align(a, i, b, j))\n    end\n\n    function R.neg(x)\n        local s, a, i = parts(x)\n        return make(-s, a, i)\n    end\n\n    -- Compute a + direction*b, with a >= b for subtraction.\n    local function combine(a, b, direction)\n        local out, carry = {}, 0\n        local n = math.max(#a, #b)\n        for p = 0, n-1 do\n            local x = p < #a and a:byte(#a-p)-48 or 0\n            local y = p < #b and b:byte(#b-p)-48 or 0\n            local z = x + direction*y + carry\n            out[n-p+1] = string.char(48 + z%10)\n            carry = math.floor(z/10)\n        end\n        out[1] = carry == 1 and '1' or ''\n        return trim(table.concat(out))\n    end\n\n    -- Base 10^6 keeps each multiply-accumulate below 2^53 on LuaJIT.\n    local function chunks(d)\n        local v = {}\n        for i = #d, 1, -6 do v[#v+1] = tonumber(d:sub(math.max(1, i-5), i)) end\n        return v\n    end\n\n    local function mul(a, b)\n        if a == '0' or b == '0' then return '0' end\n        local x, y, out = chunks(a), chunks(b), {}\n        for i = 1, #x do\n            local carry = 0\n            for j = 1, #y do\n                local p = i+j-1\n                local z = x[i]*y[j] + (out[p] or 0) + carry\n                out[p], carry = z%1000000, math.floor(z/1000000)\n            end\n            out[i+#y] = carry\n        end\n        local text = {}\n        for i = #out, 1, -1 do text[#text+1] = string.format('%06d', out[i]) end\n        return trim(table.concat(text))\n    end\n\n    local function divide(a, b, fractional)\n        if b == '0' then error('division by zero') end\n        local multiples = {[0] = '0', b}\n        for n = 2, 9 do multiples[n] = combine(multiples[n-1], b, 1) end\n        local rem, out = '0', {}\n        local function step(d)\n            rem = trim(rem .. d)\n            local n = 9\n            while cmp(rem, multiples[n]) < 0 do n = n-1 end\n            if n > 0 then rem = combine(rem, multiples[n], -1) end\n            out[#out+1] = string.char(48+n)\n        end\n        for p = 1, #a do step(a:sub(p,p)) end\n        local q = trim(table.concat(out))\n        if not fractional or rem == '0' then return q, rem, 0 end\n\n        -- A terminating reduced denominator divides 10^k for k <= log2(b).\n        -- Continue far enough to distinguish it from a repeating quotient.\n        local limit = math.max(4*#b, #b+34)\n        out = {}\n        while rem ~= '0' and #out < limit do step('0') end\n        local frac = table.concat(out)\n        if rem ~= '0' then\n            if #q > 34 then return pad(q:sub(1,34), #q-34), rem, 0 end\n            local places = q == '0' and frac:find('[^0]')+33 or 34-#q\n            frac = frac:sub(1, places)\n        end\n        return q .. frac, rem, #frac\n    end\n\n    local function power(x, sign, exponent, scale)\n        if scale ~= 0 then error('expected integer exponent') end\n        if exponent == '0' then return 1 end\n        if R.compare(x, 0) == 0 then\n            if sign < 0 then error('division by zero') end\n            return 0\n        end\n        if R.compare(x, 1) == 0 then return 1 end\n        if R.compare(x, -1) == 0 then return exponent:byte(-1)%2 == 0 and 1 or -1 end\n        local n = tonumber(exponent)\n        if n > 9007199254740991 then error('power exponent out of range') end\n        local result = 1\n        while n > 0 do\n            if n%2 == 1 then result = R.arith('*', result, x) end\n            n = math.floor(n/2)\n            if n > 0 then x = R.arith('*', x, x) end\n        end\n        if sign < 0 then return R.arith('/', 1, result) end\n        return result\n    end\n\n    function R.arith(op, x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if op == '*' then return make(s*t, mul(a,b), i+j) end\n        if op == '^' or op == '**' then return power(x, t, b, j) end\n        local k\n        a, b, k = align(a, i, b, j)\n        if op == '+' or op == '-' then\n            if op == '-' then t = -t end\n            if s == t then return make(s, combine(a,b,1), k) end\n            if cmp(a,b) < 0 then return make(t, combine(b,a,-1), k) end\n            return make(s, combine(a,b,-1), k)\n        end\n        if op == '/' or op == '//' or op == '%' then\n            local q, r, places = divide(a, b, op == '/')\n            if op == '/' then return make(s*t, q, places) end\n            if s ~= t and r ~= '0' then\n                q, r = combine(q,'1',1), combine(b,r,-1)\n            end\n            if op == '%' then return make(t, r, k) end\n            return make(s*t, q, 0)\n        end\n        error('unknown arithmetic operator: ' .. tostring(op))\n    end\n\n    function R.abs(x)\n        if R.compare(x,0) < 0 then return R.neg(x) end\n        return x\n    end\n    function R.min(x,y)\n        if R.compare(x,y) <= 0 then return x end\n        return y\n    end\n    function R.max(x,y)\n        if R.compare(x,y) >= 0 then return x end\n        return y\n    end\n    function R.clamp(x,lo,hi)\n        assert(R.compare(lo,hi) <= 0,'clamp bounds reversed')\n        if R.compare(x,lo) < 0 then return lo end\n        if R.compare(x,hi) > 0 then return hi end\n        return x\n    end\n    function R.floor(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s < 0 and -1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s < 0 and frac:find('[^0]') then return R.arith('-',v,1) end\n        return v\n    end\n    function R.ceil(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s > 0 and 1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s > 0 and frac:find('[^0]') then return R.arith('+',v,1) end\n        return v\n    end\n    function R.round(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        local whole = #a > k and a:sub(1,#a-k) or '0'\n        local frac = #a > k and a:sub(#a-k+1) or string.rep('0',k-#a)..a\n        local v = make(1,whole,0)\n        if frac:byte(1) >= 53 then v = R.arith('+',v,1) end\n        if s < 0 then return R.neg(v) end\n        return v\n    end\n    function R.gcd(a,b)\n        local _,_,ka = parts(a); local _,_,kb = parts(b)\n        assert(ka == 0 and kb == 0,'gcd expects integers')\n        local x,y = R.abs(a),R.abs(b)\n        while R.compare(y,0) ~= 0 do\n            local r = R.arith('%',x,y)\n            x,y = y,R.abs(r)\n        end\n        return x\n    end\n    function R.divmod(a,b)\n        return R.tuple(R.arith('//',a,b), R.arith('%',a,b))\n    end\n    function R.sqrt(x)\n        if R.compare(x,0) < 0 then error('sqrt of negative number') end\n        if R.compare(x,0) == 0 then return 0 end\n        local approx = tonumber(R.numberKey(x))\n        if not approx or approx == math.huge then error('number out of range for sqrt') end\n        local y = R.num(string.format('%.17g',math.sqrt(approx)))\n        for _=1,8 do y = R.arith('/',R.arith('+',y,R.arith('/',x,y)),2) end\n        return y\n    end\n    function R.pow(x,y) return R.arith('^',x,y) end\n    function R.parse_int(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?%d+$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.parse_decimal(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?[%d%.]+[eE]?[+-]?%d*$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.random() return math.random() end\n    function R.random_int(lo,hi)\n        local a,b = tonumber(R.numberKey(lo)),tonumber(R.numberKey(hi))\n        assert(a and b and a <= b,'invalid random range')\n        return math.random(a,b)\n    end\n    function R.random_seed(seed)\n        math.randomseed(tonumber(R.numberKey(seed)))\n        return R.None\n    end\n\n    mt.__tostring, mt.__unm = R.numberKey, R.neg\n    mt.__eq = function(a,b) return R.compare(a,b) == 0 end\n    mt.__lt = function(a,b) return R.compare(a,b) < 0 end\n    mt.__le = function(a,b) return R.compare(a,b) <= 0 end\n    for name, op in pairs({__add='+', __sub='-', __mul='*', __div='/', __idiv='//', __mod='%', __pow='^'}) do\n        mt[name] = function(a,b) return R.arith(op,a,b) end\n    end\nend\n\ndo\nlocal unpack = table.unpack or unpack\nlocal spread, kw, named = {}, {}, {}\nfunction R.spread(list) return setmetatable({list}, spread) end\nfunction R.kw(map) return setmetatable({map}, kw) end\nfunction R.named(name,value) return setmetatable({name,value}, named) end\n\nfunction R.args(...)\n    local a,k = R.list(), R.map('',{})\n    local function keyword(name,value)\n        assert(type(name)=='string', 'expected string keyword')\n        assert(R.get(k,name)==nil, 'duplicate keyword: '..name)\n        R.set(k,name,value)\n    end\n    for i=1,select('#',...) do\n        local v = select(i,...)\n        local marker = getmetatable(v)\n        if marker==spread then\n            assert(R.is(v[1],'List') or R.is(v[1],'Tuple'), 'expected list to spread')\n            for _,x in ipairs(v[1]) do a[#a+1]=x end\n        elseif marker==kw then\n            assert(type(v[1])=='table' and v[1].entries, 'expected keyword map')\n            for _,e in ipairs(v[1].order) do keyword(e.key,e.value) end\n        elseif marker==named then\n            keyword(v[1],v[2])\n        else\n            assert(v~=nil, 'use None instead of nil')\n            a[#a+1]=v\n        end\n    end\n    return a,k\nend\n\n-- Keep keywords marked so forwarding through a vararg wrapper is lossless.\nfunction R.call(fn,...)\n    for i=1,select('#',...) do\n        local marker = getmetatable((select(i,...)))\n        if marker==spread or marker==kw or marker==named then\n            local a,k = R.args(...)\n            if #k.order>0 then a[#a+1]=R.kw(k) end\n            return fn(unpack(a))\n        end\n    end\n    return fn(...)\nend\n\nlocal callable = {__call=function(self,...) return R.call(self.fn,...) end}\nlocal nameKey,docKey,wrappedKey = R.atom('name'),R.atom('doc'),R.atom('wrapped')\nfunction R.fn(name,fn,doc)\n    return setmetatable({kind='Fn',fn=R.catch(fn),[nameKey]=name,[docKey]=doc or R.None,[wrappedKey]=R.None}, callable)\nend\nR.FunTools = {__module=true}\nfunction R.FunTools.wraps(original)\n    return function(wrapper)\n        if type(wrapper)=='function' then wrapper=R.fn(original[nameKey],wrapper) end\n        wrapper[nameKey],wrapper[docKey],wrapper[wrappedKey] = original[nameKey],original[docKey],original\n        return wrapper\n    end\nend\nfunction R.field(v,name)\n    if v.__module then\n        assert(v[name]~=nil,'unknown field: '..name)\n        return v[name]\n    end\n    return R.get(v,R.atom(name))\nend\nfunction R.dot(receiver,name,fallback,...)\n    if receiver==R.C then return R.call(R.C[name],...) end\n    if type(receiver)=='table' and receiver.__module then\n        assert(name:sub(1,1)~='_', 'private module field: '..name)\n        local field = R.get(receiver,name)\n        assert(field~=nil, 'unknown module field: '..name)\n        return R.call(field,...)\n    end\n    if type(receiver)=='table' and (receiver.entries or receiver.kind=='Fn') then\n        local field=R.get(receiver,R.atom(name))\n        if field~=nil then return R.call(field,...) end\n    end\n    return R.call(fallback,receiver,...)\nend\n\nlocal function kind(v)\n    if R.numeric(v) then return 'Num' end\n    local t = type(v)\n    if t=='table' then return rawget(v,'kind') or t end\n    if t=='string' then return 'Str' end\n    if t=='boolean' then return 'Bool' end\n    if t=='function' then return 'Fn' end\n    return t\nend\n\n-- Split only outside nested generic arguments.\nlocal function split(s,sep)\n    local parts,start,depth = {},1,0\n    for i=1,#s do\n        local c=s:sub(i,i)\n        if c=='[' or c=='<' or c=='{' then depth=depth+1\n        elseif c==']' or c=='>' or c=='}' then depth=depth-1\n        elseif depth==0 and c==sep then\n            parts[#parts+1]=s:sub(start,i-1)\n            start=i+1\n        end\n    end\n    parts[#parts+1]=s:sub(start)\n    return parts\nend\nlocal function isChar(v)\n    return type(v)=='string' and v:match('^[%z\\1-\\127\\194-\\244][\\128-\\191]*$')~=nil\nend\nlocal function dynamicType(v)\n    local t=kind(v)\n    if t=='Num' then return R.numberKey(v):find('%.') and 'Decimal' or 'Int' end\n    if t=='Str' and isChar(v) then return 'Char' end\n    return t\nend\nlocal function matches(v,s,G)\n    local union=split(s,'|')\n    if #union>1 then\n        -- Only commit bindings from a successful alternative.\n        for _,alt in ipairs(union) do\n            local trial=setmetatable({}, {__index=G})\n            if matches(v,alt,trial) then\n                for name,t in pairs(trial) do G[name]=t end\n                return true\n            end\n        end\n        return false\n    end\n    local record,keys=s:match('^([%w_]+)%%{(.*)}$')\n    if record then\n        if kind(v)~=record or type(v)~='table' or not v.entries then return false end\n        local required,extras={},{}\n        for k in keys:gmatch('[^,]+') do\n            local prefix=k:sub(1,1)\n            if prefix==\"'\" then extras[#extras+1]=k\n            else\n                local key\n                if prefix=='@' then key=R.atom(k:sub(2))\n                else key=k:sub(2):gsub('..',function(pair) return string.char(tonumber(pair,16)) end) end\n                if R.get(v,key)==nil then return false end\n                required[key]=true\n            end\n        end\n        if #extras==0 then return true end\n        local function accepts(extra,t)\n            local g=G[extra]\n            if g==nil then return true end\n            if type(g)=='string' then return g==t end\n            if type(g)=='table' then return g[t]==true end\n            return false\n        end\n        local function repr(key)\n            if type(key)=='string' then return 's'..key end\n            if R.numeric(key) then return 'n'..R.numberKey(key) end\n            if type(key)=='table' and key.kind=='Atom' then return 'a'..key.name end\n            return type(key)..R.str(key)\n        end\n        local available={}\n        for _,e in ipairs(v.order) do\n            if not required[e.key] then\n                available[#available+1]={key=e.key,type=dynamicType(e.key)}\n            end\n        end\n        table.sort(available,function(a,b)\n            if a.type~=b.type then return a.type<b.type end\n            return repr(a.key)<repr(b.key)\n        end)\n        local assignment,used,results={},{},{}\n        local found=false\n        local function search(pos)\n            if pos>#extras then\n                found=true\n                for i,extra in ipairs(extras) do\n                    local set=results[extra]\n                    if not set then set={}; results[extra]=set end\n                    set[assignment[i]]=true\n                end\n                return\n            end\n            local extra=extras[pos]\n            for idx,cand in ipairs(available) do\n                if not used[idx] and accepts(extra,cand.type) then\n                    used[idx]=true\n                    assignment[pos]=cand.type\n                    search(pos+1)\n                    used[idx]=false\n                    assignment[pos]=nil\n                end\n            end\n        end\n        search(1)\n        if not found then return false end\n        for extra,set in pairs(results) do G[extra]=set end\n        return true\n    end\n    local base,args=s:match('^([%w_]+)%[(.*)%]$')\n    if not base then base,args=s:match('^([%w_]+)<(.*)>$') end\n    if not base then base,args=s:match(\"^([%w_]+)('[%w_]+)$\") end\n    base=base or s\n    if base=='Any' then return true end\n    if base:sub(1,1)==\"'\" then\n        local t=dynamicType(v)\n        if type(G[base])=='table' then\n            if not G[base][t] then return false end\n            G[base]=t\n            return true\n        end\n        if G[base] then return G[base]==t end\n        G[base]=t\n        return true\n    end\n    if base=='Option' then return v==R.None or (R.is(v,'Some',1) and (not args or matches(v[1],args,G))) end\n    if base=='Result' then return R.is(v,'Ok',1) or R.is(v,'Err',1) end\n    if base=='Decimal' then return R.numeric(v) end\n    if base=='Char' then return isChar(v) end\n    if base=='Number' then return R.numeric(v) end\n    if base=='Int' then return R.numeric(v) and not R.numberKey(v):find('%.') end\n    if kind(v)~=base then return false end\n    if not args then return true end\n    local types=split(args,',')\n    if base=='List' then\n        if #types~=1 then return false end\n        for _,x in ipairs(v) do if not matches(x,types[1],G) then return false end end\n    elseif base=='Map' then\n        if #types~=2 then return false end\n        for _,e in ipairs(v.order) do\n            if not matches(e.key,types[1],G) or not matches(e.value,types[2],G) then return false end\n        end\n    elseif base=='Tuple' then\n        if #types~=#v then return false end\n        for i,t in ipairs(types) do if not matches(v[i],t,G) then return false end end\n    end\n    return true\nend\nfunction R.typed(value,s,G,label)\n    assert(matches(value,(s:gsub('%s+','')),G or {}), 'expected '..(label or s)..', got '..kind(value))\n    return value\nend\nR.listAssign = R.assign\nfunction R.assign(old,new)\n    assert(kind(old)==kind(new), 'cannot assign '..kind(new)..' to '..kind(old))\n    return new\nend\n\nR.ops = {}\nlocal active = setmetatable({}, {__mode='k'})\nfunction R.bin(op,a,b)\n    local fn=R.ops[op]\n    if fn then\n        -- Re-entering the same operator from its overload uses the built-in.\n        local thread=coroutine.running() or R\n        local busy=active[thread] or {}\n        if not busy[op] then\n            active[thread],busy[op]=busy,true\n            local ok,result=pcall(R.call,fn,a,b)\n            busy[op]=nil\n            if not ok then error(result,0) end\n            return result\n        end\n    end\n    if op=='in' then return R.contains(b,a) end\n        if op=='is' then return rawequal(a,b) end\n        if op=='==' then return R.eq(a,b) end\n    if op=='!=' or op=='~=' then return not R.eq(a,b) end\n    local cmp\n    if R.numeric(a) and R.numeric(b) then\n        if op~='<' and op~='>' and op~='<=' and op~='>=' then return R.arith(op,a,b) end\n        cmp=R.compare(a,b)\n    elseif type(a)=='string' and type(b)=='string' then\n        if op=='+' or op=='..' then return a..b end\n        if op=='/' then\n            if a=='' then return b end\n            return (a:gsub('/+$',''))..'/'..(b:gsub('^/+',''))\n        end\n        cmp=a==b and 0 or (a<b and -1 or 1)\n    end\n    if cmp then\n        if op=='<' then return cmp<0 end\n        if op=='>' then return cmp>0 end\n        if op=='<=' then return cmp<=0 end\n        if op=='>=' then return cmp>=0 end\n    end\n    error('unsupported operator: '..kind(a)..' '..op..' '..kind(b))\nend\n\n-- ",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"?"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," raises an unwind marker that R.catch turns into an early return from\n-- the innermost R.fn call. This keeps ? usable inside short-circuit\n-- expressions, arguments, closures and if-expressions.\nlocal unwind = {}\nfunction R.propagate(v)\n    if R.is(v,'Err') or v==R.None then\n        error({[unwind]=true,value=v},0)\n    end\n    assert(R.is(v,'Ok',1) or R.is(v,'Some',1),'expected Result or Option')\n    return v[1]\nend\nfunction R.catch(fn)\n    return function(...)\n        local ok,value=pcall(fn,...)\n        if ok then return value end\n        if type(value)=='table' and value[unwind] then return value.value end\n        error(value,0)\n    end\nend\nend\n\n-- Higher-level pure Lua standard library used by the implicit Prelude.\ndo\nlocal task_join = R.join\nlocal function kind(v) return type(v)=='table' and v.kind or nil end\nlocal function is_some(v) return R.is(v,'Some',1) end\nlocal function is_ok(v) return R.is(v,'Ok',1) end\nlocal function is_err(v) return R.is(v,'Err',1) end\nlocal function present(v) return is_some(v) or is_ok(v) end\nlocal function message(v)\n    if type(v)=='string' then return v end\n    return R.str(v)\nend\nlocal function order(a,b)\n    if R.numeric(a) and R.numeric(b) then return R.compare(a,b) end\n    if a < b then return -1 end\n    if a > b then return 1 end\n    return 0\nend\nlocal function utf8chars(s)\n    local out = {}\n    local i,n = 1,#s\n    while i <= n do\n        local b = s:byte(i)\n        local width = 1\n        if b >= 240 then width = 4 elseif b >= 224 then width = 3 elseif b >= 192 then width = 2 end\n        if i + width - 1 > n then width = 1 end\n        out[#out+1] = s:sub(i,i+width-1)\n        i = i + width\n    end\n    return out\nend\n\n-- ---- strings ----\nfunction R.split(text, separator)\n    assert(type(text)=='string' and type(separator)=='string','split expects strings')\n    local out = R.list()\n    if separator == '' then\n        out = utf8chars(text)\n        return out\n    end\n    local pos = 1\n    while true do\n        local first,last = text:find(separator,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        pos = last + 1\n    end\n    return out\nend\nfunction R.join(items, separator)\n    if separator == nil then return task_join(items) end\n    assert(type(separator)=='string','join separator must be a string')\n    local parts = {}\n    local i = 0\n    for value in R.iter(items) do\n        i = i + 1\n        parts[i] = type(value)=='string' and value or R.str(value)\n    end\n    return table.concat(parts,separator)\nend\nfunction R.lower(text)\n    assert(type(text)=='string','lower expects a string')\n    return string.lower(text)\nend\nfunction R.upper(text)\n    assert(type(text)=='string','upper expects a string')\n    return string.upper(text)\nend\nfunction R.trim(text)\n    assert(type(text)=='string','trim expects a string')\n    return (text:gsub('^%s+',''):gsub('%s+$',''))\nend\nfunction R.trim_start(text)\n    assert(type(text)=='string','trim_start expects a string')\n    return (text:gsub('^%s+',''))\nend\nfunction R.trim_end(text)\n    assert(type(text)=='string','trim_end expects a string')\n    return (text:gsub('%s+$',''))\nend\nfunction R.starts_with(text,prefix)\n    assert(type(text)=='string' and type(prefix)=='string','starts_with expects strings')\n    return text:sub(1,#prefix) == prefix\nend\nfunction R.ends_with(text,suffix)\n    assert(type(text)=='string' and type(suffix)=='string','ends_with expects strings')\n    return suffix == '' or text:sub(#text-#suffix+1) == suffix\nend\nfunction R.replace(text,old,new)\n    assert(type(text)=='string' and type(old)=='string' and type(new)=='string','replace expects strings')\n    if old == '' then return text end\n    local out,pos = {},1\n    while true do\n        local first,last = text:find(old,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        out[#out+1] = new\n        pos = last + 1\n    end\n    return table.concat(out)\nend\nfunction R.utf8_len(text)\n    assert(type(text)=='string','utf8_len expects a string')\n    return #utf8chars(text)\nend\nfunction R.utf8_chars(text)\n    assert(type(text)=='string','utf8_chars expects a string')\n    local out = R.list()\n    for _,ch in ipairs(utf8chars(text)) do out[#out+1] = ch end\n    return out\nend\nfunction R.utf8_slice(text,first,last)\n    assert(type(text)=='string','utf8_slice expects a string')\n    local chars = utf8chars(text)\n    local i = first and tonumber(R.numberKey(first)) or 0\n    local j = last and tonumber(R.numberKey(last)) or #chars\n    assert(i >= 0 and j >= i and j <= #chars,'utf8_slice out of bounds')\n    local out = {}\n    for p=i+1,j do out[#out+1] = chars[p] end\n    return table.concat(out)\nend\n\n-- ---- Option and Result ----\nfunction R.is_some(v) return is_some(v) end\nfunction R.is_none(v) return v == R.None end\nfunction R.is_ok(v) return is_ok(v) end\nfunction R.is_err(v) return is_err(v) end\nfunction R.ok(v)\n    if is_ok(v) then return R.Some(v[1]) end\n    if is_err(v) then return R.None end\n    if v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.err(v)\n    if is_err(v) then return R.Some(v[1]) end\n    if is_ok(v) then return R.None end\n    error('expected Result')\nend\nfunction R.unwrap(v)\n    if present(v) then return v[1] end\n    if v == R.None then error('called unwrap on None') end\n    if is_err(v) then error('called unwrap on Err: '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.unwrap_err(v)\n    if is_err(v) then return v[1] end\n    if is_ok(v) then error('called unwrap_err on Ok: '..R.str(v[1])) end\n    error('expected Result')\nend\nfunction R.expect(v,text)\n    if present(v) then return v[1] end\n    local msg = message(text)\n    if v == R.None then error(msg..': None') end\n    if is_err(v) then error(msg..': '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.expect_err(v,text)\n    if is_err(v) then return v[1] end\n    local msg = message(text)\n    if is_ok(v) then error(msg..': Ok('..R.str(v[1])..')') end\n    error('expected Result')\nend\nfunction R.unwrap_or(v,fallback)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.unwrap_or_else(v,fn)\n    if present(v) then return v[1] end\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.map_err(v,fn)\n    if is_err(v) then return R.Err(fn(v[1])) end\n    if is_ok(v) or v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.and_then(v,fn)\n    if v == R.None or is_err(v) then return v end\n    if present(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.or_else(v,fn)\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    if present(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.option_or(v,fallback)\n    if present(v) then return v end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.ok_or(v,err)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(err) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.ok_or_else(v,fn)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(fn()) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.is_some_and(v,predicate)\n    if not is_some(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.is_ok_and(v,predicate)\n    if not is_ok(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.inspect(v,fn)\n    if present(v) then fn(v[1]) end\n    return v\nend\nfunction R.map_or(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.map_or_else(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None then return fallback() end\n    if is_err(v) then return fallback(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.flatten(v)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return v end\n    error('expected Option or Result')\nend\n\n-- ---- collections ----\nfunction R.flat_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        for nested in R.iter(fn(value)) do out[#out+1] = nested end\n    end\n    return out\nend\nfunction R.filter_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        local mapped = fn(value)\n        if is_some(mapped) then out[#out+1] = mapped[1] end\n    end\n    return out\nend\nfunction R.partition(items,predicate)\n    local yes,no = R.list(),R.list()\n    for value in R.iter(items) do\n        if predicate(value) then yes[#yes+1] = value else no[#no+1] = value end\n    end\n    return R.tuple(yes,no)\nend\nfunction R.group_by(items,keyfn)\n    local out = R.map('',{})\n    for value in R.iter(items) do\n        local key = keyfn(value)\n        local bucket = R.get(out,key)\n        if bucket == nil then bucket = R.list(); R.set(out,key,bucket) end\n        bucket[#bucket+1] = value\n    end\n    return out\nend\nfunction R.unique(items)\n    local out = R.list()\n    for value in R.iter(items) do\n        local exists = false\n        for _,seen in ipairs(out) do if R.eq(seen,value) then exists = true; break end end\n        if not exists then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.take(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'take count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then break end\n        out[#out+1] = value; i = i + 1\n    end\n    return out\nend\nfunction R.skip(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'skip count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then out[#out+1] = value end\n        i = i + 1\n    end\n    return out\nend\nfunction R.take_while(items,predicate)\n    local out = R.list()\n    for value in R.iter(items) do\n        if not predicate(value) then break end\n        out[#out+1] = value\n    end\n    return out\nend\nfunction R.skip_while(items,predicate)\n    local out, keeping = R.list(),false\n    for value in R.iter(items) do\n        if not keeping and not predicate(value) then keeping = true end\n        if keeping then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.min_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) < 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.max_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) > 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.sort_by(items,keyfn)\n    local out = R.collect(items)\n    local keyed = {}\n    for i,value in ipairs(out) do keyed[i] = {value=value, key=keyfn(value), index=i} end\n    table.sort(keyed,function(a,b)\n        local c = order(a.key,b.key)\n        if c ~= 0 then return c < 0 end\n        return a.index < b.index\n    end)\n    for i,item in ipairs(keyed) do out[i] = item.value end\n    return out\nend\nfunction R.index_of(items,value) return R.find(items,value) end\nfunction R.sum_by(items,fn)\n    local sum = 0\n    for value in R.iter(items) do sum = R.arith('+',sum,fn(value)) end\n    return sum\nend\n\n-- ---- maps ----\nfunction R.entries(m)\n    assert(type(m)=='table' and m.entries,'entries expects a Map')\n    local out = R.list()\n    for tuple in R.iter(m) do out[#out+1] = tuple end\n    return out\nend\nfunction R.has_key(m,key)\n    assert(type(m)=='table' and m.entries,'has_key expects a Map')\n    return R.get(m,key) ~= nil\nend\nfunction R.get_or(m,key,fallback)\n    local value = R.get(m,key)\n    if value == nil then return fallback end\n    return value\nend\nfunction R.merge(a,b)\n    assert(type(a)=='table' and a.entries and type(b)=='table' and b.entries,'merge expects Maps')\n    local name = a.kind == 'Map' and '' or a.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(a.order) do R.set(out,e.key,e.value) end\n    for _,e in ipairs(b.order) do R.set(out,e.key,e.value) end\n    return out\nend\nfunction R.map_values(m,fn)\n    assert(type(m)=='table' and m.entries,'map_values expects a Map')\n    local name = m.kind == 'Map' and '' or m.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(m.order) do R.set(out,e.key,fn(e.value)) end\n    return out\nend\nfunction R.put(m,key,value)\n    assert(type(m)=='table' and m.entries,'put expects a Map')\n    R.set(m,key,value)\n    return m\nend\nfunction R.update(m,key,fn)\n    assert(type(m)=='table' and m.entries,'update expects a Map')\n    local current = R.get(m,key)\n    if current == nil then return m end\n    R.set(m,key,fn(current))\n    return m\nend\n\n-- ---- files, environment and paths ----\nlocal function io_available() return type(io)=='table' and io.open ~= nil end\nfunction R.cli_args()\n    local out = R.list()\n    if type(arg) ~= 'table' then return out end\n    local n = 0\n    for k in pairs(arg) do if type(k)=='number' and k > n then n = k end end\n    for i=1,n do out[#out+1] = tostring(arg[i]) end\n    return out\nend\nfunction R.env(name)\n    assert(type(name)=='string','env expects a variable name')\n    local ok,value = pcall(function() return os.getenv(name) end)\n    if not ok or value == nil then return R.None end\n    return R.Some(value)\nend\nfunction R.read_file(path)\n    assert(type(path)=='string','read_file expects a path')\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'rb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local data = f:read('*a')\n    f:close()\n    if data == nil then return R.Err('cannot read file') end\n    return R.Ok(data)\nend\nfunction R.write_file(path,data)\n    assert(type(path)=='string','write_file expects a path')\n    if type(data) ~= 'string' then data = R.str(data) end\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'wb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local ok,writeErr = f:write(data)\n    f:close()\n    if not ok then return R.Err(writeErr or 'cannot write file') end\n    return R.Ok(true)\nend\nfunction R.read_stdin()\n    if type(io) ~= 'table' or io.read == nil then return R.Err('io library unavailable') end\n    local data = io.read('*a')\n    if data == nil then return R.Err('cannot read stdin') end\n    return R.Ok(data)\nend\nfunction R.exit(code)\n    local n = code and tonumber(R.numberKey(code)) or 0\n    if os and os.exit then os.exit(n) end\n    return R.None\nend\nfunction R.path_join(a,b)\n    assert(type(a)=='string' and type(b)=='string','path_join expects strings')\n    if b:sub(1,1) == '/' or a == '' then return b end\n    if b == '' then return a end\n    if a:sub(-1) == '/' then return a..b end\n    return a..'/'..b\nend\nfunction R.path_dirname(path)\n    assert(type(path)=='string','path_dirname expects a string')\n    local trimmed = path:gsub('/+$','')\n    local i = trimmed:match('^.*()/')\n    if not i then return '.' end\n    if i == 1 then return '/' end\n    return trimmed:sub(1,i-1)\nend\nfunction R.path_basename(path)\n    assert(type(path)=='string','path_basename expects a string')\n    local trimmed = path:gsub('/+$','')\n    return trimmed:match('([^/]*)$') or ''\nend\nfunction R.path_ext(path)\n    assert(type(path)=='string','path_ext expects a string')\n    local base = path:match('([^/]*)$') or ''\n    local dot = base:match('()%.')\n    while dot do\n        local nextDot = base:match('()%.',dot+1)\n        if not nextDot then break end\n        dot = nextDot\n    end\n    if not dot or dot == 1 then return '' end\n    return base:sub(dot)\nend\nend\n\n\ndo\nlocal unpack = table.unpack or unpack\nlocal function wrap(lib,name)\n    return function(...)\n        local fn=assert(lib and lib[name], 'Lua library function unavailable: '..name)\n        local args = {...}\n        for i=1,#args do\n            local v=args[i]\n            if type(v)=='table' and R.numeric(v) then\n                args[i]=tonumber(R.numberKey(v))\n            end\n        end\n        local result = fn(unpack(args))\n        if result == nil then return R.None end\n        return result\n    end\nend\nR.Lua = {__module=true}\nR.Lua.string={__module=true}\nR.Lua.string.len=wrap(string,\"len\")\nR.Lua.string.lower=wrap(string,\"lower\")\nR.Lua.string.upper=wrap(string,\"upper\")\nR.Lua.string.reverse=wrap(string,\"reverse\")\nR.Lua.string.sub=wrap(string,\"sub\")\nR.Lua.string.rep=wrap(string,\"rep\")\nR.Lua.string.char=wrap(string,\"char\")\nR.Lua.string.format=wrap(string,\"format\")\nR.Lua.string.find=wrap(string,\"find\")\nR.Lua.string.match=wrap(string,\"match\")\nR.Lua.string.gmatch=wrap(string,\"gmatch\")\nR.Lua.string.gsub=wrap(string,\"gsub\")\nR.Lua.string.byte=wrap(string,\"byte\")\nR.Lua.math={__module=true}\nR.Lua.math.abs=wrap(math,\"abs\")\nR.Lua.math.ceil=wrap(math,\"ceil\")\nR.Lua.math.floor=wrap(math,\"floor\")\nR.Lua.math.sqrt=wrap(math,\"sqrt\")\nR.Lua.math.exp=wrap(math,\"exp\")\nR.Lua.math.log=wrap(math,\"log\")\nR.Lua.math.sin=wrap(math,\"sin\")\nR.Lua.math.cos=wrap(math,\"cos\")\nR.Lua.math.tan=wrap(math,\"tan\")\nR.Lua.math.rad=wrap(math,\"rad\")\nR.Lua.math.deg=wrap(math,\"deg\")\nR.Lua.math.min=wrap(math,\"min\")\nR.Lua.math.max=wrap(math,\"max\")\nR.Lua.math.fmod=wrap(math,\"fmod\")\nR.Lua.math.modf=function(x) local a,c=math.modf(tonumber(R.numberKey(x)) or x); return R.tuple(a,c) end\nR.Lua.math.random=wrap(math,\"random\")\nR.Lua.math.randomseed=wrap(math,\"randomseed\")\nR.Lua.table={__module=true}\nR.Lua.table.concat=wrap(table,\"concat\")\nR.Lua.table.insert=wrap(table,\"insert\")\nR.Lua.table.remove=wrap(table,\"remove\")\nR.Lua.table.sort=wrap(table,\"sort\")\nR.Lua.table.pack=wrap(table,\"pack\")\nR.Lua.os={__module=true}\nR.Lua.os.clock=wrap(os,\"clock\")\nR.Lua.os.time=wrap(os,\"time\")\nR.Lua.os.date=wrap(os,\"date\")\nend\n\n\ndo\n-- R.typed asserts on mismatch and can return false on success.\nfunction R.patternTyped(v,t,G)\n    local ok = pcall(R.typed,v,t,G)\n    return ok\nend\nfunction R.patternShape(v,tag)\n    return not v.entries and (v.tag==true)==tag\nend\nfunction R.patternMap(v,name)\n    return type(v)=='table' and v.entries~=nil and (name=='' or R.is(v,name))\nend\nfunction R.patternList(v,n)\n    return R.is(v,'List') and R.len(v)>=n\nend\nfunction R.patternPrefix(v,p)\n    return type(v)=='string' and v:sub(1,#p)==p\nend\nfunction R.patternAfter(v,p)\n    return v:sub(#p+1)\nend\nfunction R.patternArgs(a,k,names,rest,kw)\n    if not rest and #a>#names then return false end\n    local used={}\n    local count=0\n    for i,name in ipairs(names) do\n        if i<=#a then\n            if name and R.get(k,name)~=nil then return false end\n        else\n            if not name or used[name] or R.get(k,name)==nil then return false end\n            used[name]=true\n            count=count+1\n        end\n    end\n    return kw or count==R.len(k)\nend\nfunction R.patternArg(a,k,i,name)\n    if i<#a then return R.get(a,i) end\n    return R.get(k,name)\nend\nfunction R.patternRest(a,n)\n    local t=R.list()\n    for i=n+1,#a do t[#t+1]=a[i] end\n    return t\nend\nfunction R.patternKeys(k,names)\n    local used,t={},R.map('',{})\n    for _,name in ipairs(names) do if name then used[name]=true end end\n    for _,e in ipairs(k.order) do\n        if not used[e.key] then R.set(t,e.key,e.value) end\n    end\n    return t\nend\nend\n\nlocal P = {}\nP[\"filter\"] = R.fn(\"filter\",assert(R[\"filter\"]),\"Keep the elements for which predicate returns true. Returns a new list in encounter order and leaves the input unchanged.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2, 3].filter(|n|{n > 1})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 3]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"map\"] = R.fn(\"map\",assert(R[\"transform\"]),\"Apply transform to each element and return the results in a new list.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2].map(|n|{n * 2})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 4]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"transform\"] = R.fn(\"transform\",assert(R[\"transform\"]),\"Apply a function to each element and collect the results in order.\")\nP[\"size\"] = R.fn(\"size\",assert(R[\"size\"]),\"Count the elements in a collection, entries in a map, or bytes in a string.\")\nP[\"len\"] = R.fn(\"len\",assert(R[\"len\"]),\"Return the number of elements, map entries, or string bytes.\")\nP[\"empty\"] = R.fn(\"empty\",assert(R[\"empty\"]),\"Return true if the collection has no elements.\")\nP[\"all\"] = R.fn(\"all\",assert(R[\"all\"]),\"Return true if every element satisfies predicate. An empty input returns true.\")\nP[\"any\"] = R.fn(\"any\",assert(R[\"any\"]),\"Return true as soon as an element satisfies predicate. An empty input returns false.\")\nP[\"for_each\"] = R.fn(\"for_each\",assert(R[\"for_each\"]),\"Call action once for each element in iteration order.\")\nP[\"sum\"] = R.fn(\"sum\",assert(R[\"sum\"]),\"Add all elements, starting from zero.\")\nP[\"reduce\"] = R.fn(\"reduce\",assert(R[\"reduce\"]),\"Combine elements from left to right. Without an initial value the first element becomes the accumulator.\")\nP[\"fold\"] = R.fn(\"fold\",assert(R[\"fold\"]),\"Start with initial and call combine(accumulator, element) for each element.\")\nP[\"collect\"] = R.fn(\"collect\",assert(R[\"collect\"]),\"Copy an iterable into a new list, consuming an iterator if supplied.\")\nP[\"enumerate\"] = R.fn(\"enumerate\",assert(R[\"enumerate\"]),\"Yield (index, element) pairs. The first index defaults to zero.\")\nP[\"range\"] = R.fn(\"range\",assert(R[\"range\"]),\"Yield numbers up to but excluding stop. Start defaults to zero and step to one. The step must be nonzero.\")\nP[\"zip\"] = R.fn(\"zip\",assert(R[\"zip\"]),\"Pair corresponding elements in order, stopping at the shorter input.\")\nP[\"keys\"] = R.fn(\"keys\",assert(R[\"keys\"]),\"Return the keys in insertion order.\")\nP[\"values\"] = R.fn(\"values\",assert(R[\"values\"]),\"Return the values in key insertion order.\")\nP[\"at\"] = R.fn(\"at\",assert(R[\"at\"]),\"Return the element at a zero-based index. An invalid index raises an error.\")\nP[\"front\"] = R.fn(\"front\",assert(R[\"front\"]),\"Return the first element. An empty list raises an error.\")\nP[\"back\"] = R.fn(\"back\",assert(R[\"back\"]),\"Return the last element. An empty list raises an error.\")\nP[\"capacity\"] = R.fn(\"capacity\",assert(R[\"capacity\"]),\"Return the logical capacity, which is at least the current size.\")\nP[\"reserve\"] = R.fn(\"reserve\",assert(R[\"reserve\"]),\"Raise the logical capacity to at least count without changing the size.\")\nP[\"shrink_to_fit\"] = R.fn(\"shrink_to_fit\",assert(R[\"shrink_to_fit\"]),\"Set the logical capacity to the current size and return the same list.\")\nP[\"insert\"] = R.fn(\"insert\",assert(R[\"insert\"]),\"Insert value before the zero-based index and return the modified list.\")\nP[\"push_back\"] = R.fn(\"push_back\",assert(R[\"push_back\"]),\"Append value in place and return the same list.\")\nP[\"push_front\"] = R.fn(\"push_front\",assert(R[\"push_front\"]),\"Insert value at the beginning and return the modified list.\")\nP[\"push\"] = R.fn(\"push\",assert(R[\"push_back\"]),\"Append value in place. Alias for push_back.\")\nP[\"append\"] = R.fn(\"append\",assert(R[\"push_back\"]),\"Append one value and return the modified list.\")\nP[\"emplace_back\"] = R.fn(\"emplace_back\",assert(R[\"push_back\"]),\"Append one value in place. Alias for push_back.\")\nP[\"remove\"] = R.fn(\"remove\",assert(R[\"remove\"]),\"Remove and return the element at a zero-based index.\")\nP[\"pop_back\"] = R.fn(\"pop_back\",assert(R[\"pop_back\"]),\"Remove and return the last element. An empty list raises an error.\")\nP[\"pop_front\"] = R.fn(\"pop_front\",assert(R[\"pop_front\"]),\"Remove and return the first element. An empty list raises an error.\")\nP[\"pop\"] = R.fn(\"pop\",assert(R[\"pop_back\"]),\"Remove and return the last element. Alias for pop_back.\")\nP[\"erase\"] = R.fn(\"erase\",assert(R[\"erase\"]),\"Remove a key or index, or erase the half-open interval [start, stop) in place.\")\nP[\"clear\"] = R.fn(\"clear\",assert(R[\"clear\"]),\"Remove all elements or entries and return the same collection.\")\nP[\"resize\"] = R.fn(\"resize\",assert(R[\"resize\"]),\"Change the list size in place. New positions hold fill, defaulting to None.\")\nP[\"extend\"] = R.fn(\"extend\",assert(R[\"extend\"]),\"Append every element of other and return the modified list.\")\nP[\"assign\"] = R.fn(\"assign\",assert(R[\"listAssign\"]),\"Replace the contents with elements from another iterable or count copies of value.\")\nP[\"slice\"] = R.fn(\"slice\",assert(R[\"slice\"]),\"Copy elements from start inclusive to stop exclusive. Omitted bounds default to zero and the list size.\")\nP[\"swap\"] = R.fn(\"swap\",assert(R[\"swap\"]),\"Exchange the contents of two lists or swap two indexed elements in place.\")\nP[\"reverse\"] = R.fn(\"reverse\",assert(R[\"reverse\"]),\"Reverse the list in place and return it.\")\nP[\"sort\"] = R.fn(\"sort\",assert(R[\"sort\"]),\"Sort the list in place. An optional comparator returns true when its first argument belongs before its second.\")\nP[\"sorted\"] = R.fn(\"sorted\",assert(R[\"sorted\"]),\"Return a sorted copy without changing the input. The optional comparator must not block.\")\nP[\"find_if\"] = R.fn(\"find_if\",assert(R[\"find_if\"]),\"Return the zero-based index of the first matching element, or -1 if none matches.\")\nP[\"find\"] = R.fn(\"find\",assert(R[\"find\"]),\"Return the first zero-based index of value, or -1 if absent.\")\nP[\"contains\"] = R.fn(\"contains\",assert(R[\"contains\"]),\"Test whether the collection contains value. For maps this tests key membership.\")\nP[\"count\"] = R.fn(\"count\",assert(R[\"count\"]),\"Count the elements equal to value.\")\nP[\"split\"] = R.fn(\"split\",assert(R[\"split\"]),\"Split text by a literal separator. An empty separator splits into UTF-8 characters.\")\nP[\"join\"] = R.fn(\"join\",assert(R[\"join\"]),\"Join values with a separator. With one task argument, wait for the spawned task.\")\nP[\"lower\"] = R.fn(\"lower\",assert(R[\"lower\"]),\"Convert ASCII letters to lowercase.\")\nP[\"upper\"] = R.fn(\"upper\",assert(R[\"upper\"]),\"Convert ASCII letters to uppercase.\")\nP[\"trim\"] = R.fn(\"trim\",assert(R[\"trim\"]),\"Remove leading and trailing whitespace.\")\nP[\"trim_start\"] = R.fn(\"trim_start\",assert(R[\"trim_start\"]),\"Remove leading whitespace.\")\nP[\"trim_end\"] = R.fn(\"trim_end\",assert(R[\"trim_end\"]),\"Remove trailing whitespace.\")\nP[\"starts_with\"] = R.fn(\"starts_with\",assert(R[\"starts_with\"]),\"Return true when text starts with prefix.\")\nP[\"ends_with\"] = R.fn(\"ends_with\",assert(R[\"ends_with\"]),\"Return true when text ends with suffix.\")\nP[\"replace\"] = R.fn(\"replace\",assert(R[\"replace\"]),\"Replace every plain occurrence of old with new.\")\nP[\"utf8_len\"] = R.fn(\"utf8_len\",assert(R[\"utf8_len\"]),\"Count Unicode code points in text.\")\nP[\"utf8_chars\"] = R.fn(\"utf8_chars\",assert(R[\"utf8_chars\"]),\"Split text into single UTF-8 characters.\")\nP[\"utf8_slice\"] = R.fn(\"utf8_slice\",assert(R[\"utf8_slice\"]),\"Extract a zero-based half-open slice by Unicode code points.\")\nP[\"is_some\"] = R.fn(\"is_some\",assert(R[\"is_some\"]),\"Return true when value is Some.\")\nP[\"is_none\"] = R.fn(\"is_none\",assert(R[\"is_none\"]),\"Return true when value is None.\")\nP[\"is_ok\"] = R.fn(\"is_ok\",assert(R[\"is_ok\"]),\"Return true when value is Ok.\")\nP[\"is_err\"] = R.fn(\"is_err\",assert(R[\"is_err\"]),\"Return true when value is Err.\")\nP[\"ok\"] = R.fn(\"ok\",assert(R[\"ok\"]),\"Convert a Result to Option: Ok(x) becomes Some(x), Err becomes None.\")\nP[\"err\"] = R.fn(\"err\",assert(R[\"err\"]),\"Convert a Result to Option: Err(e) becomes Some(e), Ok becomes None.\")\nP[\"unwrap\"] = R.fn(\"unwrap\",assert(R[\"unwrap\"]),\"Unwrap Ok or Some, raising an error for Err or None.\")\nP[\"unwrap_err\"] = R.fn(\"unwrap_err\",assert(R[\"unwrap_err\"]),\"Unwrap the error of Err, raising an error for Ok.\")\nP[\"expect\"] = R.fn(\"expect\",assert(R[\"expect\"]),\"Unwrap Ok or Some, raising message with the failing value otherwise.\")\nP[\"expect_err\"] = R.fn(\"expect_err\",assert(R[\"expect_err\"]),\"Unwrap Err, raising message with Ok otherwise.\")\nP[\"unwrap_or\"] = R.fn(\"unwrap_or\",assert(R[\"unwrap_or\"]),\"Return the contained value, or fallback for Err and None.\")\nP[\"unwrap_or_else\"] = R.fn(\"unwrap_or_else\",assert(R[\"unwrap_or_else\"]),\"Return the contained value, or call fallback lazily for Err or None.\")\nP[\"map_err\"] = R.fn(\"map_err\",assert(R[\"map_err\"]),\"Transform an Err value, leaving Ok and Option values unchanged.\")\nP[\"and_then\"] = R.fn(\"and_then\",assert(R[\"and_then\"]),\"Chain Option or Result computations without nested matching.\")\nP[\"or_else\"] = R.fn(\"or_else\",assert(R[\"or_else\"]),\"Return the value when present, otherwise call a fallback producing a value.\")\nP[\"or\"] = R.fn(\"or\",assert(R[\"option_or\"]),\"Return the value when present, otherwise return the fallback value.\")\nP[\"ok_or\"] = R.fn(\"ok_or\",assert(R[\"ok_or\"]),\"Convert None to Err(err) and Some(x) to Ok(x).\")\nP[\"ok_or_else\"] = R.fn(\"ok_or_else\",assert(R[\"ok_or_else\"]),\"Convert None to Err(fallback()) and Some(x) to Ok(x).\")\nP[\"is_some_and\"] = R.fn(\"is_some_and\",assert(R[\"is_some_and\"]),\"Return true when Some exists and satisfies predicate.\")\nP[\"is_ok_and\"] = R.fn(\"is_ok_and\",assert(R[\"is_ok_and\"]),\"Return true when Ok exists and satisfies predicate.\")\nP[\"inspect\"] = R.fn(\"inspect\",assert(R[\"inspect\"]),\"Call action on the contained value when present and return the original value.\")\nP[\"map_or\"] = R.fn(\"map_or\",assert(R[\"map_or\"]),\"Map or return a default value when Err or None.\")\nP[\"map_or_else\"] = R.fn(\"map_or_else\",assert(R[\"map_or_else\"]),\"Map or call a lazy default function when Err or None.\")\nP[\"flatten\"] = R.fn(\"flatten\",assert(R[\"flatten\"]),\"Flatten a nested Option or Result by one level.\")\nP[\"flat_map\"] = R.fn(\"flat_map\",assert(R[\"flat_map\"]),\"Map each element to an iterable and concatenate the results.\")\nP[\"filter_map\"] = R.fn(\"filter_map\",assert(R[\"filter_map\"]),\"Map elements and keep only Some results.\")\nP[\"partition\"] = R.fn(\"partition\",assert(R[\"partition\"]),\"Split elements into a tuple of passing and failing lists.\")\nP[\"group_by\"] = R.fn(\"group_by\",assert(R[\"group_by\"]),\"Group elements into a Map keyed by the result of key.\")\nP[\"unique\"] = R.fn(\"unique\",assert(R[\"unique\"]),\"Remove duplicate elements while preserving first occurrence order.\")\nP[\"take\"] = R.fn(\"take\",assert(R[\"take\"]),\"Return at most count elements from the front.\")\nP[\"skip\"] = R.fn(\"skip\",assert(R[\"skip\"]),\"Return elements after skipping the first count.\")\nP[\"take_while\"] = R.fn(\"take_while\",assert(R[\"take_while\"]),\"Take elements while predicate is true.\")\nP[\"skip_while\"] = R.fn(\"skip_while\",assert(R[\"skip_while\"]),\"Skip elements while predicate is true, then keep the rest.\")\nP[\"min_by\"] = R.fn(\"min_by\",assert(R[\"min_by\"]),\"Return Some(element) with the smallest key, or None when empty.\")\nP[\"max_by\"] = R.fn(\"max_by\",assert(R[\"max_by\"]),\"Return Some(element) with the largest key, or None when empty.\")\nP[\"sort_by\"] = R.fn(\"sort_by\",assert(R[\"sort_by\"]),\"Return a copy sorted by the key returned from keyfn.\")\nP[\"index_of\"] = R.fn(\"index_of\",assert(R[\"index_of\"]),\"Return the zero-based index of value, or -1 when absent.\")\nP[\"sum_by\"] = R.fn(\"sum_by\",assert(R[\"sum_by\"]),\"Sum values produced by fn for every element.\")\nP[\"entries\"] = R.fn(\"entries\",assert(R[\"entries\"]),\"Return key-value pairs in insertion order.\")\nP[\"has_key\"] = R.fn(\"has_key\",assert(R[\"has_key\"]),\"Return true when key exists in the map.\")\nP[\"get_or\"] = R.fn(\"get_or\",assert(R[\"get_or\"]),\"Return the value for key, or fallback when the key is absent.\")\nP[\"merge\"] = R.fn(\"merge\",assert(R[\"merge\"]),\"Return a new map containing entries of left and right; right wins on duplicates.\")\nP[\"map_values\"] = R.fn(\"map_values\",assert(R[\"map_values\"]),\"Return a new map with transform applied to each entry value.\")\nP[\"put\"] = R.fn(\"put\",assert(R[\"put\"]),\"Set a key in place and return the map.\")\nP[\"update\"] = R.fn(\"update\",assert(R[\"update\"]),\"Replace an existing value with transform(value) and return the map.\")\nP[\"abs\"] = R.fn(\"abs\",assert(R[\"abs\"]),\"Return the absolute value.\")\nP[\"min\"] = R.fn(\"min\",assert(R[\"min\"]),\"Return the smaller of two numbers.\")\nP[\"max\"] = R.fn(\"max\",assert(R[\"max\"]),\"Return the larger of two numbers.\")\nP[\"clamp\"] = R.fn(\"clamp\",assert(R[\"clamp\"]),\"Clamp x into the inclusive range [low, high].\")\nP[\"floor\"] = R.fn(\"floor\",assert(R[\"floor\"]),\"Round down to an integer.\")\nP[\"ceil\"] = R.fn(\"ceil\",assert(R[\"ceil\"]),\"Round up to an integer.\")\nP[\"round\"] = R.fn(\"round\",assert(R[\"round\"]),\"Round to the nearest integer, halves away from zero.\")\nP[\"gcd\"] = R.fn(\"gcd\",assert(R[\"gcd\"]),\"Return the greatest common divisor of two integers.\")\nP[\"divmod\"] = R.fn(\"divmod\",assert(R[\"divmod\"]),\"Return the integer quotient and remainder as a tuple.\")\nP[\"parse_int\"] = R.fn(\"parse_int\",assert(R[\"parse_int\"]),\"Parse a decimal integer, returning None when invalid.\")\nP[\"parse_decimal\"] = R.fn(\"parse_decimal\",assert(R[\"parse_decimal\"]),\"Parse a decimal number, returning None when invalid.\")\nP[\"sqrt\"] = R.fn(\"sqrt\",assert(R[\"sqrt\"]),\"Return the square root with high-precision decimal iteration.\")\nP[\"pow\"] = R.fn(\"pow\",assert(R[\"pow\"]),\"Raise x to an integer power.\")\nP[\"random\"] = R.fn(\"random\",assert(R[\"random\"]),\"Return a random decimal in [0, 1).\")\nP[\"random_int\"] = R.fn(\"random_int\",assert(R[\"random_int\"]),\"Return a random integer in [low, high].\")\nP[\"random_seed\"] = R.fn(\"random_seed\",assert(R[\"random_seed\"]),\"Seed the pseudo-random generator.\")\nP[\"cli_args\"] = R.fn(\"cli_args\",assert(R[\"cli_args\"]),\"Return command line arguments as a list of strings.\")\nP[\"env\"] = R.fn(\"env\",assert(R[\"env\"]),\"Read an environment variable as Option'Str.\")\nP[\"read_file\"] = R.fn(\"read_file\",assert(R[\"read_file\"]),\"Read a whole file as Result'Str'Str.\")\nP[\"write_file\"] = R.fn(\"write_file\",assert(R[\"write_file\"]),\"Write text to a file, returning Ok(true) or Err(message).\")\nP[\"read_stdin\"] = R.fn(\"read_stdin\",assert(R[\"read_stdin\"]),\"Read all of standard input as Result'Str'Str.\")\nP[\"exit\"] = R.fn(\"exit\",assert(R[\"exit\"]),\"Exit the process with an integer status code.\")\nP[\"path_join\"] = R.fn(\"path_join\",assert(R[\"path_join\"]),\"Join two path segments.\")\nP[\"path_dirname\"] = R.fn(\"path_dirname\",assert(R[\"path_dirname\"]),\"Return the directory portion of a path.\")\nP[\"path_basename\"] = R.fn(\"path_basename\",assert(R[\"path_basename\"]),\"Return the final component of a path.\")\nP[\"path_ext\"] = R.fn(\"path_ext\",assert(R[\"path_ext\"]),\"Return the final extension including the dot, or an empty string.\")\n\n\n") end

end
return R.None
end end
error("no matching clause for runtime_bundle") end)
v704["runtime_bundle"] = v705
local v706
v706 = R.fn("main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v707 = R.call(P["cli_args"])
if R.bin("<",R.call(P["len"],v707),R.num("2")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
local v708 = R.call(P["unwrap"],R.call(P["read_file"],R.get(v707,R.num("0"))))
local v709 = R.call(v1["lex"],v708)
local v710 = R.list(v709,R.num("0"),false)
local v711 = R.call(v47["parse_program"],v710)
local v712 = R.list(R.list(),R.list(),R.list(),R.list(),R.list(),R.list())
R.call(v662["resolve_uses"],v711,R.call(P["path_dirname"],R.get(v707,R.num("0"))),v712)
local v713 = R.call(v235["gen_program"],v711,v712)
R.call(P["unwrap"],R.call(P["write_file"],R.get(v707,R.num("1")),R.bin("+",R.bin("+",R.bin("+",R.call(v704["runtime_bundle"]),"\n"),v713),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for main") end)
R.call(v706)

end
