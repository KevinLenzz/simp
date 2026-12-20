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
do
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
v2 = R.fn("macro_fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v37 = R.patternArg(A,K,0,"msg")

do
R.call(R["print"],R.bin("+","simpc: ",v37))
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for macro_fail") end)
v1["macro_fail"] = v2
v3 = R.fn("m_startswith",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v38 = R.patternArg(A,K,0,"s")
local v39 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v38),R.call(P["len"],v39)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v38,R.num("1"),R.call(P["len"],v39)),v39)) end

end
return R.None
end end
error("no matching clause for m_startswith") end)
v1["m_startswith"] = v3
v4 = R.fn("m_endswith",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","suffix"},false,false) then
local v40 = R.patternArg(A,K,0,"s")
local v41 = R.patternArg(A,K,1,"suffix")

do
do return (R.bin(">=",R.call(P["len"],v40),R.call(P["len"],v41)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v40,R.bin("+",R.bin("-",R.call(P["len"],v40),R.call(P["len"],v41)),R.num("1")),R.call(P["len"],v40)),v41)) end

end
return R.None
end end
error("no matching clause for m_endswith") end)
v1["m_endswith"] = v4
v5 = R.fn("m_trim",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v42 = R.patternArg(A,K,0,"s")

do
local v43 = R.num("1")
local v44 = R.call(P["len"],v42)
while (R.bin("<=",v43,v44) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v42,v43),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v42,v43),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v42,v43),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v42,v43),R.num("10")))) do
v43 = R.assign(v43,R.bin("+",v43,R.num("1")))
end
while (R.bin(">=",v44,v43) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v42,v44),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v42,v44),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v42,v44),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v42,v44),R.num("10")))) do
v44 = R.assign(v44,R.bin("-",v44,R.num("1")))
end
if R.bin("<",v44,v43) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v42,v43,v44) end

end
return R.None
end end
error("no matching clause for m_trim") end)
v1["m_trim"] = v5
v6 = R.fn("m_indent",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v45 = R.patternArg(A,K,0,"s")

do
local v46 = R.num("1")
local v47 = R.call(P["len"],v45)
while (R.bin("<=",v46,v47) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v45,v46),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v45,v46),R.num("9")))) do
v46 = R.assign(v46,R.bin("+",v46,R.num("1")))
end
if R.bin("==",v46,R.num("1")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v45,R.num("1"),R.bin("-",v46,R.num("1"))) end

end
return R.None
end end
error("no matching clause for m_indent") end)
v1["m_indent"] = v6
v7 = R.fn("m_find_char",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","target","from"},false,false) then
local v48 = R.patternArg(A,K,0,"s")
local v49 = R.patternArg(A,K,1,"target")
local v50 = R.patternArg(A,K,2,"from")

do
local v51 = v50
local v52 = R.call(P["len"],v48)
while R.bin("<=",v51,v52) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v48,v51),v49) then
do return v51 end
end
v51 = R.assign(v51,R.bin("+",v51,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for m_find_char") end)
v1["m_find_char"] = v7
v8 = R.fn("m_find_sub",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","needle","from"},false,false) then
local v53 = R.patternArg(A,K,0,"s")
local v54 = R.patternArg(A,K,1,"needle")
local v55 = R.patternArg(A,K,2,"from")

do
local v56 = R.call(P["len"],v53)
local v57 = R.call(P["len"],v54)
if R.bin("==",v57,R.num("0")) then
do return v55 end
end
local v58 = v55
while R.bin("<=",R.bin("-",R.bin("+",v58,v57),R.num("1")),v56) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v53,v58,R.bin("-",R.bin("+",v58,v57),R.num("1"))),v54) then
do return v58 end
end
v58 = R.assign(v58,R.bin("+",v58,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for m_find_sub") end)
v1["m_find_sub"] = v8
v9 = R.fn("m_split_lines",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v59 = R.patternArg(A,K,0,"src")

do
local v60 = R.list()
local v61 = R.num("1")
local v62 = R.num("1")
local v63 = R.call(P["len"],v59)
while R.bin("<=",v62,v63) do
local v64 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v59,v62)
if (R.bin("==",v64,R.num("10")) or R.bin("==",v64,R.num("13"))) then
R.call(P["push_back"],v60,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v59,v61,R.bin("-",v62,R.num("1"))))
if ((R.bin("==",v64,R.num("13")) and R.bin("<=",R.bin("+",v62,R.num("1")),v63)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v59,R.bin("+",v62,R.num("1"))),R.num("10"))) then
v62 = R.assign(v62,R.bin("+",v62,R.num("1")))
end
v61 = R.assign(v61,R.bin("+",v62,R.num("1")))
end
v62 = R.assign(v62,R.bin("+",v62,R.num("1")))
end
if (R.bin("<=",v61,v63) or R.bin("==",v63,R.num("0"))) then
R.call(P["push_back"],v60,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v59,v61,v63))
end
do return v60 end

end
return R.None
end end
error("no matching clause for m_split_lines") end)
v1["m_split_lines"] = v9
v10 = R.fn("m_is_word_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v65 = R.patternArg(A,K,0,"c")

do
do return ((((R.bin(">=",v65,R.num("65")) and R.bin("<=",v65,R.num("90"))) or (R.bin(">=",v65,R.num("97")) and R.bin("<=",v65,R.num("122")))) or R.bin("==",v65,R.num("95"))) or R.bin(">=",v65,R.num("128"))) end

end
return R.None
end end
error("no matching clause for m_is_word_start") end)
v1["m_is_word_start"] = v10
v11 = R.fn("m_is_word_char",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v66 = R.patternArg(A,K,0,"c")

do
do return (R.call(v10,v66) or (R.bin(">=",v66,R.num("48")) and R.bin("<=",v66,R.num("57")))) end

end
return R.None
end end
error("no matching clause for m_is_word_char") end)
v1["m_is_word_char"] = v11
v12 = R.fn("m_word_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","i"},false,false) then
local v67 = R.patternArg(A,K,0,"s")
local v68 = R.patternArg(A,K,1,"i")

do
local v69 = R.list()
while (R.bin("<=",v68,R.call(P["len"],v67)) and R.call(v11,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v67,v68))) do
R.call(P["push_back"],v69,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v67,v68,v68))
v68 = R.assign(v68,R.bin("+",v68,R.num("1")))
end
do return R.call(P["join"],v69,"") end

end
return R.None
end end
error("no matching clause for m_word_at") end)
v1["m_word_at"] = v12
v13 = R.fn("m_parse_header",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line"},false,false) then
local v70 = R.patternArg(A,K,0,"line")

do
local v71 = R.call(v5,v70)
if ((not R.call(v3,v71,"macro ")) and (not R.call(v3,v71,"macro\\t"))) then
do return R.list() end
end
local v72 = R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v71,R.num("6"),R.call(P["len"],v71)))
if R.bin("==",R.call(P["len"],v72),R.num("0")) then
do return R.list() end
end
local v73 = R.num("1")
while (R.bin("<=",v73,R.call(P["len"],v72)) and R.call(v11,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v72,v73))) do
v73 = R.assign(v73,R.bin("+",v73,R.num("1")))
end
local v74 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v72,R.num("1"),R.bin("-",v73,R.num("1")))
if R.bin("==",R.call(P["len"],v74),R.num("0")) then
do return R.list() end
end
while (R.bin("<=",v73,R.call(P["len"],v72)) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v72,v73),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v72,v73),R.num("9")))) do
v73 = R.assign(v73,R.bin("+",v73,R.num("1")))
end
if (R.bin(">",v73,R.call(P["len"],v72)) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v72,v73),R.num("40"))) then
do return R.list() end
end
local v75 = R.call(v7,v72,R.num("41"),R.bin("+",v73,R.num("1")))
if R.bin("<",v75,R.num("0")) then
do return R.list() end
end
local v76 = R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v72,R.bin("+",v75,R.num("1")),R.call(P["len"],v72)))
if R.bin("!=",v76,"=") then
do return R.list() end
end
local v77 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v72,R.bin("+",v73,R.num("1")),R.bin("-",v75,R.num("1")))
local v78 = R.list()
local v79 = ""
if R.bin("!=",R.call(v5,v77),"") then
local v80 = R.num("1")
local v81 = R.call(P["len"],v77)
local v82 = R.num("1")
while R.bin("<=",v82,v81) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v77,v82),R.num("44")) then
local v83 = R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v77,v80,R.bin("-",v82,R.num("1"))))
if R.call(v3,v83,"*") then
v79 = R.assign(v79,R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v83,R.num("2"),R.call(P["len"],v83))))
else
R.call(P["push_back"],v78,v83)
end
v80 = R.assign(v80,R.bin("+",v82,R.num("1")))
end
v82 = R.assign(v82,R.bin("+",v82,R.num("1")))
end
local v84 = R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v77,v80,v81))
if R.bin("!=",v84,"") then
if R.call(v3,v84,"*") then
v79 = R.assign(v79,R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v84,R.num("2"),R.call(P["len"],v84))))
else
R.call(P["push_back"],v78,v84)
end
end
end
do return R.list(v74,v78,v79) end

end
return R.None
end end
error("no matching clause for m_parse_header") end)
v1["m_parse_header"] = v13
v14 = R.fn("m_find_macro",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"defs","name"},false,false) then
local v85 = R.patternArg(A,K,0,"defs")
local v86 = R.patternArg(A,K,1,"name")

do
for v87 in R.iter(v85) do
if true then
local v88 = v87

if R.bin("==",R.get(v88,R.num("0")),v86) then
do return v88 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for m_find_macro") end)
v1["m_find_macro"] = v14
v15 = R.fn("m_collect",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v89 = R.patternArg(A,K,0,"src")

do
local v90 = R.call(v9,v89)
local v91 = R.list()
local v92 = R.list()
local v93 = R.num("0")
while R.bin("<",v93,R.call(P["len"],v90)) do
local v94 = R.list()
if (R.call(v3,R.call(v5,R.get(v90,v93)),"macro ") or R.call(v3,R.call(v5,R.get(v90,v93)),"macro\\t")) then
v94 = R.assign(v94,R.call(v13,R.get(v90,v93)))
if R.bin("==",R.call(P["len"],v94),R.num("0")) then
R.call(v2,"invalid mac definition")
end
end
if R.bin("==",R.call(P["len"],v94),R.num("0")) then
R.call(P["push_back"],v92,R.get(v90,v93))
v93 = R.assign(v93,R.bin("+",v93,R.num("1")))
else
local v95 = R.call(v6,R.get(v90,v93))
local v96 = ""
local v97 = R.list()
v93 = R.assign(v93,R.bin("+",v93,R.num("1")))
while R.bin("<",v93,R.call(P["len"],v90)) do
local v98 = R.get(v90,v93)
local v99 = R.call(v5,v98)
if R.bin("==",v99,"") then
R.call(P["push_back"],v97,"")
v93 = R.assign(v93,R.bin("+",v93,R.num("1")))
else
local v100 = R.call(v6,v98)
if R.bin("<=",R.call(P["len"],v100),R.call(P["len"],v95)) then
break
end
if R.bin("==",v96,"") then
v96 = R.assign(v96,v100)
end
if (not R.call(v3,v100,v96)) then
R.call(v2,"inconsistent mac indentation")
end
R.call(P["push_back"],v97,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v98,R.bin("+",R.call(P["len"],v96),R.num("1")),R.call(P["len"],v98)))
v93 = R.assign(v93,R.bin("+",v93,R.num("1")))
end
end
R.call(v16,v97)
if R.bin("==",R.call(P["len"],v97),R.num("0")) then
R.call(v2,"expected indented mac body")
end
R.call(P["push_back"],v91,R.list(R.get(v94,R.num("0")),R.get(v94,R.num("1")),R.get(v94,R.num("2")),v97))
R.call(P["push_back"],v92,"")
end
end
do return R.list(v91,R.call(P["join"],v92,"\n")) end

end
return R.None
end end
error("no matching clause for m_collect") end)
v1["m_collect"] = v15
v16 = R.fn("remove_trailing_empty",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v101 = R.patternArg(A,K,0,"items")

do
while (R.bin(">",R.call(P["len"],v101),R.num("0")) and R.bin("==",R.call(v5,R.get(v101,R.bin("-",R.call(P["len"],v101),R.num("1")))),"")) do
R.call(P["remove"],v101,R.bin("-",R.call(P["len"],v101),R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for remove_trailing_empty") end)
v1["remove_trailing_empty"] = v16
v17 = R.fn("m_env_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"env","name"},false,false) then
local v102 = R.patternArg(A,K,0,"env")
local v103 = R.patternArg(A,K,1,"name")

do
local v104 = R.bin("-",R.call(P["len"],v102),R.num("1"))
while R.bin(">=",v104,R.num("0")) do
if R.bin("==",R.get(R.get(v102,v104),R.num("0")),v103) then
do return R.get(R.get(v102,v104),R.num("1")) end
end
v104 = R.assign(v104,R.bin("-",v104,R.num("1")))
end
do return R.list() end

end
return R.None
end end
error("no matching clause for m_env_get") end)
v1["m_env_get"] = v17
v18 = R.fn("m_env_set",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"env","name","value"},false,false) then
local v105 = R.patternArg(A,K,0,"env")
local v106 = R.patternArg(A,K,1,"name")
local v107 = R.patternArg(A,K,2,"value")

do
local v108 = R.list()
for v109 in R.iter(v105) do
if true then
local v110 = v109

R.call(P["push_back"],v108,v110)
end end
R.call(P["push_back"],v108,R.list(v106,v107))
do return v108 end

end
return R.None
end end
error("no matching clause for m_env_set") end)
v1["m_env_set"] = v18
v19 = R.fn("m_bool",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"b"},false,false) then
local v111 = R.patternArg(A,K,0,"b")

do
if v111 then
do return R.list("str","true") end
end
do return R.list("str","false") end

end
return R.None
end end
error("no matching clause for m_bool") end)
v1["m_bool"] = v19
v20 = R.fn("m_truth",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"v"},false,false) then
local v112 = R.patternArg(A,K,0,"v")

do
if R.bin("==",R.call(P["len"],v112),R.num("0")) then
do return false end
end
if R.bin("==",R.get(v112,R.num("0")),"list") then
do return R.bin(">",R.call(P["len"],R.get(v112,R.num("1"))),R.num("0")) end
end
local v113 = R.get(v112,R.num("1"))
do return (((R.bin("!=",v113,"") and R.bin("!=",v113,"false")) and R.bin("!=",v113,"nil")) and R.bin("!=",v113,"0")) end

end
return R.None
end end
error("no matching clause for m_truth") end)
v1["m_truth"] = v20
v21 = R.fn("m_repr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"v"},false,false) then
local v114 = R.patternArg(A,K,0,"v")

do
if R.bin("==",R.call(P["len"],v114),R.num("0")) then
do return "" end
end
if R.bin("==",R.get(v114,R.num("0")),"list") then
do return R.call(P["join"],R.get(v114,R.num("1")),",") end
end
do return R.get(v114,R.num("1")) end

end
return R.None
end end
error("no matching clause for m_repr") end)
v1["m_repr"] = v21
v22 = R.fn("m_skip_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","i","quote"},false,false) then
local v115 = R.patternArg(A,K,0,"s")
local v116 = R.patternArg(A,K,1,"i")
local v117 = R.patternArg(A,K,2,"quote")

do
local v118 = R.call(P["len"],v115)
local v119 = R.bin("+",v116,R.num("1"))
while R.bin("<=",v119,v118) do
local v120 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v115,v119)
if (R.bin("==",v120,R.num("92")) and R.bin("!=",v117,R.num("96"))) then
v119 = R.assign(v119,R.bin("+",v119,R.num("2")))
elseif R.bin("==",v120,v117) then
do return R.bin("+",v119,R.num("1")) end
else
v119 = R.assign(v119,R.bin("+",v119,R.num("1")))
end
end
do return R.bin("+",v118,R.num("1")) end

end
return R.None
end end
error("no matching clause for m_skip_string") end)
v1["m_skip_string"] = v22
v23 = R.fn("m_find_op",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","op","word"},false,false) then
local v121 = R.patternArg(A,K,0,"s")
local v122 = R.patternArg(A,K,1,"op")
local v123 = R.patternArg(A,K,2,"word")

do
local v124 = R.num("1")
local v125 = R.call(P["len"],v121)
local v126 = R.num("0")
while R.bin("<=",v124,v125) do
local v127 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v121,v124)
if ((R.bin("==",v127,R.num("34")) or R.bin("==",v127,R.num("39"))) or R.bin("==",v127,R.num("96"))) then
v124 = R.assign(v124,R.call(v22,v121,v124,v127))
elseif ((R.bin("==",v127,R.num("40")) or R.bin("==",v127,R.num("91"))) or R.bin("==",v127,R.num("123"))) then
v126 = R.assign(v126,R.bin("+",v126,R.num("1")))
v124 = R.assign(v124,R.bin("+",v124,R.num("1")))
elseif ((R.bin("==",v127,R.num("41")) or R.bin("==",v127,R.num("93"))) or R.bin("==",v127,R.num("125"))) then
v126 = R.assign(v126,R.bin("-",v126,R.num("1")))
v124 = R.assign(v124,R.bin("+",v124,R.num("1")))
elseif (R.bin("==",v126,R.num("0")) and R.call(v3,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v121,v124,v125),v122)) then
local v128 = true
if v123 then
local v129 = (R.bin("==",v124,R.num("1")) or (not R.call(v11,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v121,R.bin("-",v124,R.num("1"))))))
local v130 = R.bin("+",v124,R.call(P["len"],v122))
local v131 = (R.bin(">",v130,v125) or (not R.call(v11,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v121,v130))))
v128 = R.assign(v128,(v129 and v131))
end
if v128 then
do return v124 end
end
v124 = R.assign(v124,R.bin("+",v124,R.num("1")))
else
v124 = R.assign(v124,R.bin("+",v124,R.num("1")))
end
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for m_find_op") end)
v1["m_find_op"] = v23
v24 = R.fn("m_split_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v132 = R.patternArg(A,K,0,"s")

do
local v133 = R.list()
local v134 = R.num("1")
local v135 = R.num("0")
local v136 = R.num("1")
local v137 = R.call(P["len"],v132)
while R.bin("<=",v136,v137) do
local v138 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v132,v136)
if ((R.bin("==",v138,R.num("34")) or R.bin("==",v138,R.num("39"))) or R.bin("==",v138,R.num("96"))) then
v136 = R.assign(v136,R.call(v22,v132,v136,v138))
elseif ((R.bin("==",v138,R.num("40")) or R.bin("==",v138,R.num("91"))) or R.bin("==",v138,R.num("123"))) then
v135 = R.assign(v135,R.bin("+",v135,R.num("1")))
v136 = R.assign(v136,R.bin("+",v136,R.num("1")))
elseif ((R.bin("==",v138,R.num("41")) or R.bin("==",v138,R.num("93"))) or R.bin("==",v138,R.num("125"))) then
v135 = R.assign(v135,R.bin("-",v135,R.num("1")))
v136 = R.assign(v136,R.bin("+",v136,R.num("1")))
elseif (R.bin("==",v138,R.num("44")) and R.bin("==",v135,R.num("0"))) then
R.call(P["push_back"],v133,R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v132,v134,R.bin("-",v136,R.num("1")))))
v134 = R.assign(v134,R.bin("+",v136,R.num("1")))
v136 = R.assign(v136,R.bin("+",v136,R.num("1")))
else
v136 = R.assign(v136,R.bin("+",v136,R.num("1")))
end
end
local v139 = R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v132,v134,v137))
if R.bin("!=",v139,"") then
R.call(P["push_back"],v133,v139)
end
do return v133 end

end
return R.None
end end
error("no matching clause for m_split_list") end)
v1["m_split_list"] = v24
v25 = R.fn("m_unquote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v140 = R.patternArg(A,K,0,"s")

do
if R.bin(">=",R.call(P["len"],v140),R.num("2")) then
local v141 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v140,R.num("1"))
if ((R.bin("==",v141,R.num("34")) or R.bin("==",v141,R.num("39"))) or R.bin("==",v141,R.num("96"))) then
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v140,R.num("2"),R.bin("-",R.call(P["len"],v140),R.num("1"))) end
end
end
do return v140 end

end
return R.None
end end
error("no matching clause for m_unquote") end)
v1["m_unquote"] = v25
v26 = R.fn("m_eval",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"expr","env"},false,false) then
local v142 = R.patternArg(A,K,0,"expr")
local v143 = R.patternArg(A,K,1,"env")

do
local v144 = R.call(v5,v142)
local v145 = R.call(v23,v144,"||",false)
if R.bin("<",v145,R.num("0")) then
v145 = R.assign(v145,R.call(v23,v144," or ",true))
end
if R.bin(">",v145,R.num("0")) then
local v146 = R.call(v26,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v144,R.num("1"),R.bin("-",v145,R.num("1"))),v143)
if R.call(v20,v146) then
do return R.call(v19,true) end
end
local v147 = R.call(v26,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v144,R.bin("+",v145,R.num("2")),R.call(P["len"],v144)),v143)
do return R.call(v19,R.call(v20,v147)) end
end
v145 = R.assign(v145,R.call(v23,v144,"&&",false))
if R.bin("<",v145,R.num("0")) then
v145 = R.assign(v145,R.call(v23,v144," and ",true))
end
if R.bin(">",v145,R.num("0")) then
local v148 = R.call(v26,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v144,R.num("1"),R.bin("-",v145,R.num("1"))),v143)
if (not R.call(v20,v148)) then
do return R.call(v19,false) end
end
local v149 = R.call(v26,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v144,R.bin("+",v145,R.num("2")),R.call(P["len"],v144)),v143)
do return R.call(v19,R.call(v20,v149)) end
end
v145 = R.assign(v145,R.call(v23,v144,"==",false))
if R.bin(">",v145,R.num("0")) then
local v150 = R.call(v26,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v144,R.num("1"),R.bin("-",v145,R.num("1"))),v143)
local v151 = R.call(v26,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v144,R.bin("+",v145,R.num("2")),R.call(P["len"],v144)),v143)
do return R.call(v19,R.bin("==",R.call(v21,v150),R.call(v21,v151))) end
end
v145 = R.assign(v145,R.call(v23,v144,"!=",false))
if R.bin(">",v145,R.num("0")) then
local v152 = R.call(v26,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v144,R.num("1"),R.bin("-",v145,R.num("1"))),v143)
local v153 = R.call(v26,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v144,R.bin("+",v145,R.num("2")),R.call(P["len"],v144)),v143)
do return R.call(v19,R.bin("!=",R.call(v21,v152),R.call(v21,v153))) end
end
if R.call(v3,v144,"not ") then
do return R.call(v19,(not R.call(v20,R.call(v26,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v144,R.num("5"),R.call(P["len"],v144)),v143)))) end
end
if R.call(v3,v144,"!") then
do return R.call(v19,(not R.call(v20,R.call(v26,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v144,R.num("2"),R.call(P["len"],v144)),v143)))) end
end
if (R.bin(">=",R.call(P["len"],v144),R.num("2")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v144,R.num("1")),R.num("34"))) then
do return R.list("str",R.call(v25,v144)) end
end
if (R.bin(">=",R.call(P["len"],v144),R.num("2")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v144,R.num("1")),R.num("39"))) then
do return R.list("str",R.call(v25,v144)) end
end
if (R.bin(">=",R.call(P["len"],v144),R.num("2")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v144,R.num("1")),R.num("96"))) then
do return R.list("str",R.call(v25,v144)) end
end
if (R.call(v3,v144,"[") and R.call(v4,v144,"]")) then
local v154 = R.call(v24,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v144,R.num("2"),R.bin("-",R.call(P["len"],v144),R.num("1"))))
local v155 = R.list()
for v156 in R.iter(v154) do
if true then
local v157 = v156

R.call(P["push_back"],v155,R.call(v21,R.call(v26,v157,v143)))
end end
do return R.list("list",v155) end
end
if R.bin("==",v144,"true") then
do return R.call(v19,true) end
end
if ((R.bin("==",v144,"false") or R.bin("==",v144,"nil")) or R.bin("==",v144,"None")) then
do return R.call(v19,false) end
end
local v158 = R.call(v17,v143,v144)
if R.bin("==",R.call(P["len"],v158),R.num("0")) then
R.call(v2,R.bin("+","unknown template name ",v144))
end
do return v158 end

end
return R.None
end end
error("no matching clause for m_eval") end)
v1["m_eval"] = v26
v27 = R.fn("m_strip_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","start","stop","base"},false,false) then
local v159 = R.patternArg(A,K,0,"lines")
local v160 = R.patternArg(A,K,1,"start")
local v161 = R.patternArg(A,K,2,"stop")
local v162 = R.patternArg(A,K,3,"base")

do
local v163 = R.list()
local v164 = ""
for v165 in R.iter(R.call(P["range"],v160,v161)) do
if true then
local v166 = v165

local v167 = R.get(v159,v166)
if (R.bin("!=",R.call(v5,v167),"") and R.bin("==",v164,"")) then
v164 = R.assign(v164,R.call(v6,v167))
end
end end
local v168 = v160
while R.bin("<",v168,v161) do
local v169 = R.get(v159,v168)
if R.bin("==",R.call(v5,v169),"") then
R.call(P["push_back"],v163,"")
else
R.call(P["push_back"],v163,R.bin("+",v162,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v169,R.bin("+",R.call(P["len"],v164),R.num("1")),R.call(P["len"],v169))))
end
v168 = R.assign(v168,R.bin("+",v168,R.num("1")))
end
do return v163 end

end
return R.None
end end
error("no matching clause for m_strip_block") end)
v1["m_strip_block"] = v27
v28 = R.fn("m_subst_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line","env"},false,false) then
local v170 = R.patternArg(A,K,0,"line")
local v171 = R.patternArg(A,K,1,"env")

do
local v172 = R.list()
local v173 = R.num("1")
local v174 = R.call(P["len"],v170)
while R.bin("<=",v173,v174) do
local v175 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v170,v173)
if ((R.bin("==",v175,R.num("34")) or R.bin("==",v175,R.num("39"))) or R.bin("==",v175,R.num("96"))) then
local v176 = R.call(v22,v170,v173,v175)
R.call(P["push_back"],v172,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,v173,R.bin("-",v176,R.num("1"))))
v173 = R.assign(v173,v176)
elseif (R.bin("==",v175,R.num("35")) or ((R.bin("==",v175,R.num("47")) and R.bin("<",v173,v174)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v170,R.bin("+",v173,R.num("1"))),R.num("47")))) then
R.call(P["push_back"],v172,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,v173,v174))
v173 = R.assign(v173,R.bin("+",v174,R.num("1")))
elseif ((R.bin("==",v175,R.num("123")) and R.bin("<",v173,v174)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v170,R.bin("+",v173,R.num("1"))),R.num("123"))) then
local v177 = R.call(v8,v170,"}}",R.bin("+",v173,R.num("2")))
if R.bin("<",v177,R.num("0")) then
R.call(v2,"unterminated template placeholder")
end
local v178 = R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,R.bin("+",v173,R.num("2")),R.bin("-",v177,R.num("1"))))
local v179 = R.call(v26,v178,v171)
R.call(P["push_back"],v172,R.call(v21,v179))
v173 = R.assign(v173,R.bin("+",v177,R.num("2")))
else
R.call(P["push_back"],v172,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,v173,v173))
v173 = R.assign(v173,R.bin("+",v173,R.num("1")))
end
end
do return R.call(P["join"],v172,"") end

end
return R.None
end end
error("no matching clause for m_subst_line") end)
v1["m_subst_line"] = v28
v29 = R.fn("m_block_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","start","base"},false,false) then
local v180 = R.patternArg(A,K,0,"lines")
local v181 = R.patternArg(A,K,1,"start")
local v182 = R.patternArg(A,K,2,"base")

do
local v183 = v181
while R.bin("<",v183,R.call(P["len"],v180)) do
local v184 = R.get(v180,v183)
if R.bin("==",R.call(v5,v184),"") then
v183 = R.assign(v183,R.bin("+",v183,R.num("1")))
elseif R.bin(">",R.call(P["len"],R.call(v6,v184)),R.call(P["len"],v182)) then
v183 = R.assign(v183,R.bin("+",v183,R.num("1")))
else
break
end
end
do return v183 end

end
return R.None
end end
error("no matching clause for m_block_end") end)
v1["m_block_end"] = v29
v30 = R.fn("m_render",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","env","depth"},false,false) then
local v185 = R.patternArg(A,K,0,"lines")
local v186 = R.patternArg(A,K,1,"env")
local v187 = R.patternArg(A,K,2,"depth")

do
if R.bin(">",v187,R.num("64")) then
R.call(v2,"template nesting limit exceeded")
end
local v188 = R.list()
local v189 = R.num("0")
while R.bin("<",v189,R.call(P["len"],v185)) do
local v190 = R.get(v185,v189)
local v191 = R.call(v5,v190)
local v192 = R.call(v6,v190)
if (R.call(v3,v191,"{%") and R.call(v4,v191,"%}")) then
local v193 = R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v191,R.num("3"),R.bin("-",R.call(P["len"],v191),R.num("2"))))
if R.call(v3,v193,"if ") then
local v194 = R.call(v29,v185,R.bin("+",v189,R.num("1")),v192)
local v195 = R.call(v27,v185,R.bin("+",v189,R.num("1")),v194,v192)
local v196 = R.list()
if (R.bin("<",v194,R.call(P["len"],v185)) and R.call(v3,R.call(v5,R.get(v185,v194)),"{% else")) then
local v197 = R.call(v29,v185,R.bin("+",v194,R.num("1")),v192)
v196 = R.assign(v196,R.call(v27,v185,R.bin("+",v194,R.num("1")),v197,v192))
v194 = R.assign(v194,v197)
end
local v198 = R.call(v26,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v193,R.num("4"),R.call(P["len"],v193)),v186)
local v199 = R.list()
if R.call(v20,v198) then
v199 = R.assign(v199,v195)
else
v199 = R.assign(v199,v196)
end
for v200 in R.iter(R.call(v30,v199,v186,R.bin("+",v187,R.num("1")))) do
if true then
local v201 = v200

R.call(P["push_back"],v188,v201)
end end
v189 = R.assign(v189,v194)
elseif R.call(v3,v193,"for ") then
local v202 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v193,R.num("5"),R.call(P["len"],v193))
local v203 = R.call(v8,v202," in ",R.num("1"))
if R.bin("<",v203,R.num("1")) then
R.call(v2,"invalid for directive")
end
local v204 = R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v202,R.num("1"),R.bin("-",v203,R.num("1"))))
local v205 = R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v202,R.bin("+",v203,R.num("4")),R.call(P["len"],v202)))
local v206 = R.call(v29,v185,R.bin("+",v189,R.num("1")),v192)
local v207 = R.call(v27,v185,R.bin("+",v189,R.num("1")),v206,v192)
local v208 = R.call(v26,v205,v186)
if R.bin("!=",R.get(v208,R.num("0")),"list") then
R.call(v2,"for directive expects a list")
end
for v209 in R.iter(R.get(v208,R.num("1"))) do
if true then
local v210 = v209

local v211 = R.call(v18,v186,v204,R.list("str",v210))
for v212 in R.iter(R.call(v30,v207,v211,R.bin("+",v187,R.num("1")))) do
if true then
local v213 = v212

R.call(P["push_back"],v188,v213)
end end
end end
v189 = R.assign(v189,v206)
elseif R.call(v3,v193,"else") then
R.call(v2,"unexpected else directive")
else
R.call(v2,"invalid template directive")
end
else
R.call(P["push_back"],v188,R.call(v28,v190,v186))
v189 = R.assign(v189,R.bin("+",v189,R.num("1")))
end
end
do return v188 end

end
return R.None
end end
error("no matching clause for m_render") end)
v1["m_render"] = v30
v31 = R.fn("m_parse_call_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","open_at"},false,false) then
local v214 = R.patternArg(A,K,0,"src")
local v215 = R.patternArg(A,K,1,"open_at")

do
local v216 = R.call(P["len"],v214)
local v217 = R.list()
local v218 = R.bin("+",v215,R.num("1"))
local v219 = v218
local v220 = R.num("0")
while R.bin("<=",v219,v216) do
local v221 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v214,v219)
if ((R.bin("==",v221,R.num("34")) or R.bin("==",v221,R.num("39"))) or R.bin("==",v221,R.num("96"))) then
v219 = R.assign(v219,R.call(v22,v214,v219,v221))
elseif ((R.bin("==",v221,R.num("47")) and R.bin("<",v219,v216)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v214,R.bin("+",v219,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v219,v216) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v214,v219),R.num("10"))) do
v219 = R.assign(v219,R.bin("+",v219,R.num("1")))
end
elseif R.bin("==",v221,R.num("35")) then
while (R.bin("<=",v219,v216) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v214,v219),R.num("10"))) do
v219 = R.assign(v219,R.bin("+",v219,R.num("1")))
end
elseif ((R.bin("==",v221,R.num("40")) or R.bin("==",v221,R.num("91"))) or R.bin("==",v221,R.num("123"))) then
v220 = R.assign(v220,R.bin("+",v220,R.num("1")))
v219 = R.assign(v219,R.bin("+",v219,R.num("1")))
elseif ((R.bin("==",v221,R.num("41")) or R.bin("==",v221,R.num("93"))) or R.bin("==",v221,R.num("125"))) then
if R.bin("==",v220,R.num("0")) then
if R.bin("!=",v221,R.num("41")) then
R.call(v2,"mismatched mac argument delimiter")
end
local v222 = R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v214,v218,R.bin("-",v219,R.num("1"))))
if R.bin("!=",v222,"") then
R.call(P["push_back"],v217,v222)
end
do return R.list(v217,R.bin("+",v219,R.num("1"))) end
end
v220 = R.assign(v220,R.bin("-",v220,R.num("1")))
v219 = R.assign(v219,R.bin("+",v219,R.num("1")))
elseif (R.bin("==",v221,R.num("44")) and R.bin("==",v220,R.num("0"))) then
local v223 = R.call(v5,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v214,v218,R.bin("-",v219,R.num("1"))))
if R.bin("==",v223,"") then
R.call(v2,"empty mac argument")
end
R.call(P["push_back"],v217,v223)
v218 = R.assign(v218,R.bin("+",v219,R.num("1")))
v219 = R.assign(v219,R.bin("+",v219,R.num("1")))
else
v219 = R.assign(v219,R.bin("+",v219,R.num("1")))
end
end
R.call(v2,"unterminated mac call")
do return R.list(v217,R.bin("+",v216,R.num("1"))) end

end
return R.None
end end
error("no matching clause for m_parse_call_args") end)
v1["m_parse_call_args"] = v31
v32 = R.fn("m_line_indent_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","start"},false,false) then
local v224 = R.patternArg(A,K,0,"src")
local v225 = R.patternArg(A,K,1,"start")

do
local v226 = v225
while (R.bin(">",v226,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v224,R.bin("-",v226,R.num("1"))),R.num("10"))) do
v226 = R.assign(v226,R.bin("-",v226,R.num("1")))
end
local v227 = v226
while (R.bin("<",v227,v225) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v224,v227),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v224,v227),R.num("9")))) do
v227 = R.assign(v227,R.bin("+",v227,R.num("1")))
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v224,v226,R.bin("-",v227,R.num("1"))) end

end
return R.None
end end
error("no matching clause for m_line_indent_at") end)
v1["m_line_indent_at"] = v32
v33 = R.fn("m_render_call",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"mac","args"},false,false) then
local v228 = R.patternArg(A,K,0,"mac")
local v229 = R.patternArg(A,K,1,"args")

do
local v230 = R.get(v228,R.num("1"))
local v231 = R.get(v228,R.num("2"))
if (R.bin("<",R.call(P["len"],v229),R.call(P["len"],v230)) or (R.bin("==",v231,"") and R.bin("!=",R.call(P["len"],v229),R.call(P["len"],v230)))) then
R.call(v2,R.bin("+","wrong argument count for mac ",R.get(v228,R.num("0"))))
end
local v232 = R.list()
local v233 = R.num("0")
while R.bin("<",v233,R.call(P["len"],v230)) do
v232 = R.assign(v232,R.call(v18,v232,R.get(v230,v233),R.list("str",R.get(v229,v233))))
v233 = R.assign(v233,R.bin("+",v233,R.num("1")))
end
if R.bin("!=",v231,"") then
local v234 = R.list()
local v235 = R.call(P["len"],v230)
while R.bin("<",v235,R.call(P["len"],v229)) do
R.call(P["push_back"],v234,R.get(v229,v235))
v235 = R.assign(v235,R.bin("+",v235,R.num("1")))
end
v232 = R.assign(v232,R.call(v18,v232,v231,R.list("list",v234)))
end
local v236 = R.call(v30,R.get(v228,R.num("3")),v232,R.num("0"))
do return R.call(P["join"],v236,"\n") end

end
return R.None
end end
error("no matching clause for m_render_call") end)
v1["m_render_call"] = v33
v34 = R.fn("m_expand_calls",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","defs","depth"},false,false) then
local v237 = R.patternArg(A,K,0,"src")
local v238 = R.patternArg(A,K,1,"defs")
local v239 = R.patternArg(A,K,2,"depth")

do
if R.bin(">",v239,R.num("64")) then
R.call(v2,"mac recursion limit exceeded")
end
local v240 = R.list()
local v241 = R.num("1")
local v242 = R.call(P["len"],v237)
while R.bin("<=",v241,v242) do
local v243 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,v241)
if R.bin("==",v243,R.num("34")) then
if ((R.bin("<=",R.bin("+",v241,R.num("2")),v242) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v241,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v241,R.num("2"))),R.num("34"))) then
local v244 = R.bin("+",v241,R.num("3"))
while (R.bin("<=",R.bin("+",v244,R.num("2")),v242) and (not ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,v244),R.num("34")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v244,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v244,R.num("2"))),R.num("34"))))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,v244),R.num("92")) then
v244 = R.assign(v244,R.bin("+",v244,R.num("2")))
else
v244 = R.assign(v244,R.bin("+",v244,R.num("1")))
end
end
if R.bin("<=",R.bin("+",v244,R.num("2")),v242) then
v244 = R.assign(v244,R.bin("+",v244,R.num("3")))
end
R.call(P["push_back"],v240,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v237,v241,R.bin("-",v244,R.num("1"))))
v241 = R.assign(v241,v244)
else
local v245 = R.call(v22,v237,v241,R.num("34"))
R.call(P["push_back"],v240,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v237,v241,R.bin("-",v245,R.num("1"))))
v241 = R.assign(v241,v245)
end
elseif R.bin("==",v243,R.num("96")) then
local v246 = R.call(v22,v237,v241,R.num("96"))
R.call(P["push_back"],v240,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v237,v241,R.bin("-",v246,R.num("1"))))
v241 = R.assign(v241,v246)
elseif ((R.bin("==",v243,R.num("47")) and R.bin("<",v241,v242)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v241,R.num("1"))),R.num("47"))) then
local v247 = v241
while (R.bin("<=",v247,v242) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,v247),R.num("10"))) do
v247 = R.assign(v247,R.bin("+",v247,R.num("1")))
end
R.call(P["push_back"],v240,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v237,v241,R.bin("-",v247,R.num("1"))))
v241 = R.assign(v241,v247)
elseif R.bin("==",v243,R.num("35")) then
local v248 = v241
while (R.bin("<=",v248,v242) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,v248),R.num("10"))) do
v248 = R.assign(v248,R.bin("+",v248,R.num("1")))
end
R.call(P["push_back"],v240,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v237,v241,R.bin("-",v248,R.num("1"))))
v241 = R.assign(v241,v248)
elseif ((R.bin("==",v243,R.num("47")) and R.bin("<",v241,v242)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v241,R.num("1"))),R.num("42"))) then
local v249 = R.bin("+",v241,R.num("2"))
while (R.bin("<=",R.bin("+",v249,R.num("1")),v242) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,v249),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v249,R.num("1"))),R.num("47"))))) do
v249 = R.assign(v249,R.bin("+",v249,R.num("1")))
end
R.call(P["push_back"],v240,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v237,v241,R.bin("+",v249,R.num("1"))))
v241 = R.assign(v241,R.bin("+",v249,R.num("2")))
elseif (((R.bin("==",v243,R.num("40")) and R.bin("<=",R.bin("+",v241,R.num("2")),v242)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v241,R.num("1"))),R.num("42"))) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v241,R.num("2"))),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v241,R.num("2"))),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v241,R.num("2"))),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v241,R.num("2"))),R.num("13")))) then
local v250 = R.bin("+",v241,R.num("2"))
while (R.bin("<=",R.bin("+",v250,R.num("1")),v242) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,v250),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("+",v250,R.num("1"))),R.num("41"))))) do
v250 = R.assign(v250,R.bin("+",v250,R.num("1")))
end
R.call(P["push_back"],v240,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v237,v241,R.bin("+",v250,R.num("1"))))
v241 = R.assign(v241,R.bin("+",v250,R.num("2")))
elseif R.call(v10,v243) then
local v251 = v241
local v252 = R.call(v12,v237,v241)
v241 = R.assign(v241,R.bin("+",v241,R.call(P["len"],v252)))
local v253 = R.call(v14,v238,v252)
local v254 = (R.bin(">",v251,R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,R.bin("-",v251,R.num("1"))),R.num("46")))
if (R.bin(">",R.call(P["len"],v253),R.num("0")) and (not v254)) then
local v255 = v241
while (R.bin("<=",v255,v242) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,v255),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,v255),R.num("9")))) do
v255 = R.assign(v255,R.bin("+",v255,R.num("1")))
end
if (R.bin("<=",v255,v242) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v237,v255),R.num("40"))) then
local v256 = R.call(v31,v237,v255)
local v257 = R.get(v256,R.num("0"))
local v258 = R.get(v256,R.num("1"))
local v259 = R.call(v34,R.call(v33,v253,v257),v238,R.bin("+",v239,R.num("1")))
local v260 = R.call(v32,v237,v251)
if R.bin("!=",v260,"") then
v259 = R.assign(v259,R.call(v35,v259,v260))
end
R.call(P["push_back"],v240,v259)
v241 = R.assign(v241,v258)
else
R.call(P["push_back"],v240,v252)
end
else
R.call(P["push_back"],v240,v252)
end
else
R.call(P["push_back"],v240,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v237,v241,v241))
v241 = R.assign(v241,R.bin("+",v241,R.num("1")))
end
end
do return R.call(P["join"],v240,"") end

end
return R.None
end end
error("no matching clause for m_expand_calls") end)
v1["m_expand_calls"] = v34
v35 = R.fn("m_replace_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"text","indent"},false,false) then
local v261 = R.patternArg(A,K,0,"text")
local v262 = R.patternArg(A,K,1,"indent")

do
local v263 = R.list()
local v264 = R.num("1")
local v265 = R.call(P["len"],v261)
while R.bin("<=",v264,v265) do
local v266 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,v264)
if R.bin("==",v266,R.num("10")) then
R.call(P["push_back"],v263,R.bin("+","\n",v262))
else
R.call(P["push_back"],v263,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v261,v264,v264))
end
v264 = R.assign(v264,R.bin("+",v264,R.num("1")))
end
do return R.call(P["join"],v263,"") end

end
return R.None
end end
error("no matching clause for m_replace_newline") end)
v1["m_replace_newline"] = v35
v36 = R.fn("expand_macros",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v267 = R.patternArg(A,K,0,"src")

do
local v268 = R.call(v15,v267)
local v269 = R.get(v268,R.num("0"))
if R.bin("==",R.call(P["len"],v269),R.num("0")) then
do return v267 end
end
local v270 = R.get(v268,R.num("1"))
if R.call(v4,v267,"\n") then
v270 = R.assign(v270,R.bin("+",v270,"\n"))
end
do return R.call(v34,v270,v269,R.num("0")) end

end
return R.None
end end
error("no matching clause for expand_macros") end)
v1["expand_macros"] = v36
end
local v271 = {__module=true}
do
local v272 = ""
local v273
v273 = R.fn("set_lex_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v274 = R.patternArg(A,K,0,"name")

do
v272 = R.assign(v272,v274)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_lex_file") end)
v271["set_lex_file"] = v273
local v275
v275 = R.fn("is_letter",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v276 = R.patternArg(A,K,0,"c")

do
do return (((R.bin(">=",v276,R.num("65")) and R.bin("<=",v276,R.num("90"))) or (R.bin(">=",v276,R.num("97")) and R.bin("<=",v276,R.num("122")))) or R.bin("==",v276,R.num("95"))) end

end
return R.None
end end
error("no matching clause for is_letter") end)
v271["is_letter"] = v275
local v277
v277 = R.fn("is_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v278 = R.patternArg(A,K,0,"c")

do
do return (R.bin(">=",v278,R.num("48")) and R.bin("<=",v278,R.num("57"))) end

end
return R.None
end end
error("no matching clause for is_digit") end)
v271["is_digit"] = v277
local v279
v279 = R.fn("is_space",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v280 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v280,R.num("32")) or R.bin("==",v280,R.num("9"))) end

end
return R.None
end end
error("no matching clause for is_space") end)
v271["is_space"] = v279
local v281
v281 = R.fn("is_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v282 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v282,R.num("10")) or R.bin("==",v282,R.num("13"))) end

end
return R.None
end end
error("no matching clause for is_newline") end)
v271["is_newline"] = v281
local v283
v283 = R.fn("newline_len",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","i","n"},false,false) then
local v284 = R.patternArg(A,K,0,"src")
local v285 = R.patternArg(A,K,1,"i")
local v286 = R.patternArg(A,K,2,"n")

do
if (((R.bin("<=",v285,v286) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v284,v285),R.num("13"))) and R.bin("<=",R.bin("+",v285,R.num("1")),v286)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v284,R.bin("+",v285,R.num("1"))),R.num("10"))) then
do return R.num("2") end
end
do return R.num("1") end

end
return R.None
end end
error("no matching clause for newline_len") end)
v271["newline_len"] = v283
local v287
v287 = R.fn("lex_line_starts",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v288 = R.patternArg(A,K,0,"src")

do
local v289 = R.list(R.num("1"))
local v290 = R.num("1")
local v291 = R.call(P["len"],v288)
while R.bin("<=",v290,v291) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v288,v290),R.num("10")) then
R.call(P["push_back"],v289,R.bin("+",v290,R.num("1")))
end
v290 = R.assign(v290,R.bin("+",v290,R.num("1")))
end
do return v289 end

end
return R.None
end end
error("no matching clause for lex_line_starts") end)
v271["lex_line_starts"] = v287
local v292
v292 = R.fn("lex_line_col",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st","pos"},false,false) then
local v293 = R.patternArg(A,K,0,"st")
local v294 = R.patternArg(A,K,1,"pos")

do
local v295 = R.get(v293,R.num("7"))
local v296 = R.num("0")
local v297 = R.bin("-",R.call(P["len"],v295),R.num("1"))
while R.bin("<",v296,v297) do
local v298 = R.bin("/",R.bin("+",R.bin("+",v296,v297),R.num("1")),R.num("2"))
v298 = R.assign(v298,R.bin("-",v298,R.bin("%",v298,R.num("1"))))
if R.bin("<=",R.get(v295,v298),v294) then
v296 = R.assign(v296,v298)
else
v297 = R.assign(v297,R.bin("-",v298,R.num("1")))
end
end
do return R.list(R.bin("+",v296,R.num("1")),R.bin("+",R.bin("-",v294,R.get(v295,v296)),R.num("1"))) end

end
return R.None
end end
error("no matching clause for lex_line_col") end)
v271["lex_line_col"] = v292
local v299
v299 = R.fn("push_token",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st","kind","text","pos"},false,false) then
local v300 = R.patternArg(A,K,0,"st")
local v301 = R.patternArg(A,K,1,"kind")
local v302 = R.patternArg(A,K,2,"text")
local v303 = R.patternArg(A,K,3,"pos")

do
local v304 = R.call(v292,v300,v303)
R.call(P["push_back"],R.get(v300,R.num("5")),R.list(v301,v302,R.get(v304,R.num("0")),R.get(v304,R.num("1"))))
do return R["None"] end

end
return R.None
end end
error("no matching clause for push_token") end)
v271["push_token"] = v299
local v305
v305 = R.fn("lex_fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","pos","msg"},false,false) then
local v306 = R.patternArg(A,K,0,"src")
local v307 = R.patternArg(A,K,1,"pos")
local v308 = R.patternArg(A,K,2,"msg")

do
local v309 = R.num("1")
local v310 = R.num("1")
local v311 = R.num("1")
while (R.bin("<",v311,v307) and R.bin("<=",v311,R.call(P["len"],v306))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v306,v311),R.num("10")) then
v309 = R.assign(v309,R.bin("+",v309,R.num("1")))
v310 = R.assign(v310,R.num("1"))
else
v310 = R.assign(v310,R.bin("+",v310,R.num("1")))
end
v311 = R.assign(v311,R.bin("+",v311,R.num("1")))
end
if R.bin("!=",v272,"") then
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",v272),":"),R.call(R["str"],v309)),":"),R.call(R["str"],v310)),": "),v308))
else
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",R.call(R["str"],v309)),":"),R.call(R["str"],v310)),": "),v308))
end
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for lex_fail") end)
v271["lex_fail"] = v305
local v312
v312 = R.fn("lex_at_line_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v313 = R.patternArg(A,K,0,"st")

do
if ((not R.get(v313,R.num("3"))) or R.bin("!=",R.get(v313,R.num("4")),R.num("0"))) then
do return true end
end
local v314 = R.get(v313,R.num("0"))
local v315 = R.get(v313,R.num("2"))
local v316 = R.get(v313,R.num("1"))
local v317 = R.num("0")
while (R.bin("<=",v316,v315) and R.call(v279,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v314,v316))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v314,v316),R.num("9")) then
v317 = R.assign(v317,R.bin("+",v317,R.num("4")))
else
v317 = R.assign(v317,R.bin("+",v317,R.num("1")))
end
v316 = R.assign(v316,R.bin("+",v316,R.num("1")))
end
if R.bin(">",v316,v315) then
R.set(v313,R.num("1"),v316)
do return false end
end
local v318 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v314,v316)
if R.call(v281,v318) then
v316 = R.assign(v316,R.bin("+",v316,R.call(v283,v314,v316,v315)))
R.set(v313,R.num("1"),v316)
do return false end
end
if ((R.bin("==",v318,R.num("47")) and R.bin("<=",R.bin("+",v316,R.num("1")),v315)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v314,R.bin("+",v316,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v316,v315) and (not R.call(v281,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v314,v316)))) do
v316 = R.assign(v316,R.bin("+",v316,R.num("1")))
end
R.set(v313,R.num("1"),v316)
do return false end
end
local v319 = R.get(v313,R.num("6"))
local v320 = R.get(v319,R.bin("-",R.call(P["len"],v319),R.num("1")))
if R.bin(">",v317,v320) then
local v321 = R.get(v313,R.num("5"))
local v322 = R.bin("-",R.call(P["len"],v321),R.num("1"))
while (R.bin(">=",v322,R.num("0")) and R.bin("==",R.get(R.get(v321,v322),R.num("0")),"nl")) do
v322 = R.assign(v322,R.bin("-",v322,R.num("1")))
end
if (R.bin(">=",v322,R.num("0")) and (R.bin("==",R.get(R.get(v321,v322),R.num("1")),"|") or R.bin("==",R.get(R.get(v321,v322),R.num("1")),"||"))) then
R.set(v313,R.num("1"),v316)
R.set(v313,R.num("3"),false)
do return true end
end
R.call(P["push_back"],v319,v317)
R.call(v299,v313,"indent","",v316)
elseif R.bin("<",v317,v320) then
while (R.bin(">",R.call(P["len"],v319),R.num("1")) and R.bin("<",v317,R.get(v319,R.bin("-",R.call(P["len"],v319),R.num("1"))))) do
R.call(P["remove"],v319,R.bin("-",R.call(P["len"],v319),R.num("1")))
R.call(v299,v313,"dedent","",v316)
end
end
R.set(v313,R.num("1"),v316)
R.set(v313,R.num("3"),false)
do return true end

end
return R.None
end end
error("no matching clause for lex_at_line_start") end)
v271["lex_at_line_start"] = v312
local v323
v323 = R.fn("scan_one",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v324 = R.patternArg(A,K,0,"st")

do
local v325 = R.get(v324,R.num("0"))
local v326 = R.get(v324,R.num("2"))
local v327 = R.get(v324,R.num("1"))
local v328 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v327)
if R.call(v279,v328) then
R.set(v324,R.num("1"),R.bin("+",v327,R.num("1")))
do return R["None"] end
end
if R.call(v281,v328) then
if R.bin("==",R.get(v324,R.num("4")),R.num("0")) then
R.call(v299,v324,"nl","\n",v327)
R.set(v324,R.num("3"),true)
end
R.set(v324,R.num("1"),R.bin("+",v327,R.call(v283,v325,v327,v326)))
do return R["None"] end
end
if ((R.bin("==",v328,R.num("47")) and R.bin("<=",R.bin("+",v327,R.num("1")),v326)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v327,R.num("1"))),R.num("47"))) then
local v329 = v327
while (R.bin("<=",v329,v326) and (not R.call(v281,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v329)))) do
v329 = R.assign(v329,R.bin("+",v329,R.num("1")))
end
R.set(v324,R.num("1"),v329)
do return R["None"] end
end
if ((R.bin("==",v328,R.num("47")) and R.bin("<=",R.bin("+",v327,R.num("1")),v326)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v327,R.num("1"))),R.num("42"))) then
local v330 = R.bin("+",v327,R.num("2"))
while (R.bin("<=",R.bin("+",v330,R.num("1")),v326) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v330),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v330,R.num("1"))),R.num("47"))))) do
v330 = R.assign(v330,R.bin("+",v330,R.num("1")))
end
if R.bin(">",R.bin("+",v330,R.num("1")),v326) then
R.call(v305,v325,v327,"unterminated block comment")
end
R.set(v324,R.num("1"),R.bin("+",v330,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v328,R.num("40")) and R.bin("<=",R.bin("+",v327,R.num("2")),v326)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v327,R.num("1"))),R.num("42"))) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v327,R.num("2"))),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v327,R.num("2"))),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v327,R.num("2"))),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v327,R.num("2"))),R.num("13")))) then
local v331 = R.bin("+",v327,R.num("2"))
while (R.bin("<=",R.bin("+",v331,R.num("1")),v326) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v331),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v331,R.num("1"))),R.num("41"))))) do
v331 = R.assign(v331,R.bin("+",v331,R.num("1")))
end
if R.bin(">",R.bin("+",v331,R.num("1")),v326) then
R.call(v305,v325,v327,"unterminated doc comment")
end
R.call(v299,v324,"doc",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v325,R.bin("+",v327,R.num("2")),R.bin("-",v331,R.num("1"))),v327)
R.set(v324,R.num("1"),R.bin("+",v331,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v328,R.num("34")) and R.bin("<=",R.bin("+",v327,R.num("2")),v326)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v327,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v327,R.num("2"))),R.num("34"))) then
local v332 = R.bin("+",v327,R.num("3"))
local v333 = false
while R.bin("<=",R.bin("+",v332,R.num("2")),v326) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v332),R.num("92")) then
v332 = R.assign(v332,R.bin("+",v332,R.num("2")))
elseif ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v332),R.num("34")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v332,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v332,R.num("2"))),R.num("34"))) then
v332 = R.assign(v332,R.bin("+",v332,R.num("3")))
v333 = R.assign(v333,true)
break
else
v332 = R.assign(v332,R.bin("+",v332,R.num("1")))
end
end
if (not v333) then
R.call(v305,v325,v327,"unterminated multiline string")
end
R.call(v299,v324,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v325,v327,R.bin("-",v332,R.num("1"))),v327)
R.set(v324,R.num("1"),v332)
do return R["None"] end
end
if R.bin("==",v328,R.num("34")) then
local v334 = R.bin("+",v327,R.num("1"))
local v335 = false
while R.bin("<=",v334,v326) do
local v336 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v334)
if R.bin("==",v336,R.num("92")) then
v334 = R.assign(v334,R.bin("+",v334,R.num("2")))
elseif R.bin("==",v336,R.num("34")) then
v334 = R.assign(v334,R.bin("+",v334,R.num("1")))
v335 = R.assign(v335,true)
break
else
v334 = R.assign(v334,R.bin("+",v334,R.num("1")))
end
end
if (not v335) then
R.call(v305,v325,v327,"unterminated string")
end
R.call(v299,v324,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v325,v327,R.bin("-",v334,R.num("1"))),v327)
R.set(v324,R.num("1"),v334)
do return R["None"] end
end
if R.bin("==",v328,R.num("96")) then
local v337 = R.bin("+",v327,R.num("1"))
while (R.bin("<=",v337,v326) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v337),R.num("96"))) do
v337 = R.assign(v337,R.bin("+",v337,R.num("1")))
end
if R.bin(">",v337,v326) then
R.call(v305,v325,v327,"unterminated raw string")
end
v337 = R.assign(v337,R.bin("+",v337,R.num("1")))
R.call(v299,v324,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v325,v327,R.bin("-",v337,R.num("1"))),v327)
R.set(v324,R.num("1"),v337)
do return R["None"] end
end
if R.call(v277,v328) then
local v338 = v327
while (R.bin("<=",v338,v326) and R.call(v277,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v338))) do
v338 = R.assign(v338,R.bin("+",v338,R.num("1")))
end
if ((R.bin("<=",R.bin("+",v338,R.num("1")),v326) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v338),R.num("46"))) and R.call(v277,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v338,R.num("1"))))) then
v338 = R.assign(v338,R.bin("+",v338,R.num("1")))
while (R.bin("<=",v338,v326) and R.call(v277,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v338))) do
v338 = R.assign(v338,R.bin("+",v338,R.num("1")))
end
end
if (R.bin("<=",v338,v326) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v338),R.num("101")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v338),R.num("69")))) then
local v339 = R.bin("+",v338,R.num("1"))
if (R.bin("<=",v339,v326) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v339),R.num("43")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v339),R.num("45")))) then
v339 = R.assign(v339,R.bin("+",v339,R.num("1")))
end
if (R.bin("<=",v339,v326) and R.call(v277,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v339))) then
v338 = R.assign(v338,v339)
while (R.bin("<=",v338,v326) and R.call(v277,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v338))) do
v338 = R.assign(v338,R.bin("+",v338,R.num("1")))
end
end
end
R.call(v299,v324,"num",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v325,v327,R.bin("-",v338,R.num("1"))),v327)
R.set(v324,R.num("1"),v338)
do return R["None"] end
end
if ((R.bin("==",v328,R.num("64")) and R.bin("<=",R.bin("+",v327,R.num("1")),v326)) and R.call(v275,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v327,R.num("1"))))) then
local v340 = R.bin("+",v327,R.num("1"))
while (R.bin("<=",v340,v326) and (R.call(v275,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v340)) or R.call(v277,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v340)))) do
v340 = R.assign(v340,R.bin("+",v340,R.num("1")))
end
R.call(v299,v324,"atom",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v325,v327,R.bin("-",v340,R.num("1"))),v327)
R.set(v324,R.num("1"),v340)
do return R["None"] end
end
if ((R.bin("==",v328,R.num("36")) and R.bin("<=",R.bin("+",v327,R.num("1")),v326)) and R.call(v275,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,R.bin("+",v327,R.num("1"))))) then
local v341 = R.bin("+",v327,R.num("1"))
while (R.bin("<=",v341,v326) and (R.call(v275,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v341)) or R.call(v277,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v341)))) do
v341 = R.assign(v341,R.bin("+",v341,R.num("1")))
end
R.call(v299,v324,"name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v325,v327,R.bin("-",v341,R.num("1"))),v327)
R.set(v324,R.num("1"),v341)
do return R["None"] end
end
if R.call(v275,v328) then
local v342 = v327
while (R.bin("<=",v342,v326) and (R.call(v275,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v342)) or R.call(v277,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v325,v342)))) do
v342 = R.assign(v342,R.bin("+",v342,R.num("1")))
end
R.call(v299,v324,"name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v325,v327,R.bin("-",v342,R.num("1"))),v327)
R.set(v324,R.num("1"),v342)
do return R["None"] end
end
local v343 = ""
if R.bin("<=",R.bin("+",v327,R.num("2")),v326) then
v343 = R.assign(v343,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v325,v327,R.bin("+",v327,R.num("2"))))
end
if R.bin("==",v343,"...") then
R.call(v299,v324,"op",v343,v327)
R.set(v324,R.num("1"),R.bin("+",v327,R.num("3")))
do return R["None"] end
end
local v344 = ""
if R.bin("<=",R.bin("+",v327,R.num("1")),v326) then
v344 = R.assign(v344,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v325,v327,R.bin("+",v327,R.num("1"))))
end
if ((((((((((((((R.bin("==",v344,":=") or R.bin("==",v344,"=>")) or R.bin("==",v344,"==")) or R.bin("==",v344,"!=")) or R.bin("==",v344,">=")) or R.bin("==",v344,"<=")) or R.bin("==",v344,"&&")) or R.bin("==",v344,"||")) or R.bin("==",v344,"->")) or R.bin("==",v344,"<-")) or R.bin("==",v344,"..")) or R.bin("==",v344,"**")) or R.bin("==",v344,"<>")) or R.bin("==",v344,"::")) or R.bin("==",v344,"\\\\")) then
R.call(v299,v324,"op",v344,v327)
R.set(v324,R.num("1"),R.bin("+",v327,R.num("2")))
do return R["None"] end
end
local v345 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v325,v327,v327)
if ((R.bin("==",v345,"(") or R.bin("==",v345,"[")) or R.bin("==",v345,"{")) then
R.set(v324,R.num("4"),R.bin("+",R.get(v324,R.num("4")),R.num("1")))
elseif ((R.bin("==",v345,")") or R.bin("==",v345,"]")) or R.bin("==",v345,"}")) then
R.set(v324,R.num("4"),R.bin("-",R.get(v324,R.num("4")),R.num("1")))
end
R.call(v299,v324,"op",v345,v327)
R.set(v324,R.num("1"),R.bin("+",v327,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for scan_one") end)
v271["scan_one"] = v323
local v346
v346 = R.fn("lex",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v347 = R.patternArg(A,K,0,"src")

do
v347 = R.assign(v347,R.call(v1["expand_macros"],v347))
local v348 = R.list(v347,R.num("1"),R.call(P["len"],v347),true,R.num("0"),R.list(),R.list(R.num("0")),R.call(v287,v347))
while R.bin("<=",R.get(v348,R.num("1")),R.get(v348,R.num("2"))) do
local v349 = R.call(v312,v348)
if (v349 and R.bin("<=",R.get(v348,R.num("1")),R.get(v348,R.num("2")))) then
R.call(v323,v348)
end
end
local v350 = R.get(v348,R.num("5"))
if (R.bin("==",R.call(P["len"],v350),R.num("0")) or R.bin("!=",R.get(R.get(v350,R.bin("-",R.call(P["len"],v350),R.num("1"))),R.num("0")),"nl")) then
R.call(v299,v348,"nl","\n",R.bin("+",R.get(v348,R.num("2")),R.num("1")))
end
local v351 = R.get(v348,R.num("6"))
while R.bin(">",R.call(P["len"],v351),R.num("1")) do
R.call(P["remove"],v351,R.bin("-",R.call(P["len"],v351),R.num("1")))
R.call(v299,v348,"dedent","",R.bin("+",R.get(v348,R.num("2")),R.num("1")))
end
R.call(v299,v348,"eof","",R.bin("+",R.get(v348,R.num("2")),R.num("1")))
do return v350 end

end
return R.None
end end
error("no matching clause for lex") end)
v271["lex"] = v346
end
local v352 = {__module=true}
do
local v353
local v354
local v355
local v356
local v357
local v358
local v359
local v360
local v361
local v362
local v363
local v364
local v365
local v366
local v367
local v368
local v369
local v370
local v371
local v372
local v373
local v374
local v375
local v376
local v377
local v378
local v379
local v380
local v381
local v382
local v383
local v384
local v385
local v386
local v387
local v388
local v389
local v390
local v391
local v392
local v393
local v394
local v395
local v396
local v397
local v398
local v399
local v400
local v401
local v402
local v403
local v404
local v405 = R.list("","",R.num("1"),R.num("1"))
local v406 = ""
v353 = R.fn("set_source_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v407 = R.patternArg(A,K,0,"name")

do
v406 = R.assign(v406,v407)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_source_file") end)
v352["set_source_file"] = v353
v354 = R.fn("fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v408 = R.patternArg(A,K,0,"msg")

do
local v409 = v405
if R.bin(">",R.call(P["len"],v409),R.num("3")) then
if R.bin("!=",v406,"") then
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",v406),":"),R.call(R["str"],R.get(v409,R.num("2")))),":"),R.call(R["str"],R.get(v409,R.num("3")))),": "),v408))
else
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",R.call(R["str"],R.get(v409,R.num("2")))),":"),R.call(R["str"],R.get(v409,R.num("3")))),": "),v408))
end
else
R.call(R["print"],R.bin("+","simpc: ",v408))
end
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for fail") end)
v352["fail"] = v354
v355 = R.fn("tk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v410 = R.patternArg(A,K,0,"ps")

do
local v411 = R.get(v410,R.num("0"))
local v412 = R.get(v410,R.num("1"))
if R.bin("<",v412,R.call(P["len"],v411)) then
local v413 = R.get(v411,v412)
v405 = R.assign(v405,v413)
do return v413 end
end
v405 = R.assign(v405,R.list("eof","",R.num("0"),R.num("0")))
do return R.list("eof","",R.num("0"),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk") end)
v352["tk"] = v355
v356 = R.fn("tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v414 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v355,v414),R.num("1")) end

end
return R.None
end end
error("no matching clause for tt") end)
v352["tt"] = v356
v357 = R.fn("tk_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v415 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v355,v415),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk_kind") end)
v352["tk_kind"] = v357
v358 = R.fn("next_tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v416 = R.patternArg(A,K,0,"ps")

do
local v417 = R.get(v416,R.num("0"))
local v418 = R.bin("+",R.get(v416,R.num("1")),R.num("1"))
if R.bin("<",v418,R.call(P["len"],v417)) then
do return R.get(R.get(v417,v418),R.num("1")) end
end
do return "" end

end
return R.None
end end
error("no matching clause for next_tt") end)
v352["next_tt"] = v358
v359 = R.fn("tok_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","offset"},false,false) then
local v419 = R.patternArg(A,K,0,"ps")
local v420 = R.patternArg(A,K,1,"offset")

do
local v421 = R.get(v419,R.num("0"))
local v422 = R.bin("+",R.get(v419,R.num("1")),v420)
if R.bin("<",v422,R.call(P["len"],v421)) then
do return R.get(v421,v422) end
end
do return R.list("eof","",R.num("0"),R.num("0")) end

end
return R.None
end end
error("no matching clause for tok_at") end)
v352["tok_at"] = v359
v360 = R.fn("adv",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v423 = R.patternArg(A,K,0,"ps")

do
R.set(v423,R.num("1"),R.bin("+",R.get(v423,R.num("1")),R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for adv") end)
v352["adv"] = v360
v361 = R.fn("eat",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v424 = R.patternArg(A,K,0,"ps")
local v425 = R.patternArg(A,K,1,"text")

do
if R.bin("==",R.call(v356,v424),v425) then
R.call(v360,v424)
do return true end
end
do return false end

end
return R.None
end end
error("no matching clause for eat") end)
v352["eat"] = v361
v362 = R.fn("token_label",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v426 = R.patternArg(A,K,0,"ps")

do
local v427 = R.call(v355,v426)
if R.bin("==",R.get(v427,R.num("0")),"nl") then
do return "newline" end
end
if R.bin("==",R.get(v427,R.num("0")),"eof") then
do return "end of file" end
end
if R.bin("==",R.get(v427,R.num("1")),"") then
do return R.get(v427,R.num("0")) end
end
do return R.get(v427,R.num("1")) end

end
return R.None
end end
error("no matching clause for token_label") end)
v352["token_label"] = v362
v363 = R.fn("need",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v428 = R.patternArg(A,K,0,"ps")
local v429 = R.patternArg(A,K,1,"text")

do
if (not R.call(v361,v428,v429)) then
R.call(v354,R.bin("+",R.bin("+",R.bin("+","expected ",v429)," got "),R.call(v362,v428)))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for need") end)
v352["need"] = v363
v364 = R.fn("need_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v430 = R.patternArg(A,K,0,"ps")
local v431 = R.patternArg(A,K,1,"kind")

do
if R.bin("!=",R.call(v357,v430),v431) then
R.call(v354,R.bin("+",R.bin("+",R.bin("+","expected ",v431)," token got "),R.call(v362,v430)))
end
R.call(v360,v430)
do return R["None"] end

end
return R.None
end end
error("no matching clause for need_kind") end)
v352["need_kind"] = v364
v365 = R.fn("end_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v432 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v357,v432),"nl") then
R.call(v360,v432)
elseif (R.bin(">",R.call(P["len"],v432),R.num("2")) and R.get(v432,R.num("2"))) then
R.set(v432,R.num("2"),false)
else
R.call(v364,v432,"nl")
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for end_statement") end)
v352["end_statement"] = v365
v366 = R.fn("trim_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v433 = R.patternArg(A,K,0,"s")

do
local v434 = R.num("1")
local v435 = R.call(P["len"],v433)
while (R.bin("<=",v434,v435) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v433,v434),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v433,v434),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v433,v434),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v433,v434),R.num("13")))) do
v434 = R.assign(v434,R.bin("+",v434,R.num("1")))
end
while (R.bin(">=",v435,v434) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v433,v435),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v433,v435),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v433,v435),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v433,v435),R.num("13")))) do
v435 = R.assign(v435,R.bin("-",v435,R.num("1")))
end
if R.bin("<",v435,v434) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v433,v434,v435) end

end
return R.None
end end
error("no matching clause for trim_doc") end)
v352["trim_doc"] = v366
v367 = R.fn("pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v436 = R.patternArg(A,K,0,"ps")

do
if R.bin(">",R.call(P["len"],v436),R.num("4")) then
do return R.get(v436,R.num("4")) end
end
do return "" end

end
return R.None
end end
error("no matching clause for pending_doc") end)
v352["pending_doc"] = v367
v368 = R.fn("set_pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v437 = R.patternArg(A,K,0,"ps")
local v438 = R.patternArg(A,K,1,"text")

do
while R.bin("<=",R.call(P["len"],v437),R.num("4")) do
R.call(P["push_back"],v437,"")
end
R.set(v437,R.num("4"),v438)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_pending_doc") end)
v352["set_pending_doc"] = v368
v369 = R.fn("clear_pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v439 = R.patternArg(A,K,0,"ps")

do
while R.bin("<=",R.call(P["len"],v439),R.num("4")) do
R.call(P["push_back"],v439,"")
end
R.set(v439,R.num("4"),"")
do return R["None"] end

end
return R.None
end end
error("no matching clause for clear_pending_doc") end)
v352["clear_pending_doc"] = v369
v370 = R.fn("prec",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"oper"},false,false) then
local v440 = R.patternArg(A,K,0,"oper")

do
if (R.bin("==",v440,"or") or R.bin("==",v440,"||")) then
do return R.num("1") end
end
if (R.bin("==",v440,"and") or R.bin("==",v440,"&&")) then
do return R.num("2") end
end
if (((((R.bin("==",v440,"==") or R.bin("==",v440,"!=")) or R.bin("==",v440,"<")) or R.bin("==",v440,"<=")) or R.bin("==",v440,">")) or R.bin("==",v440,">=")) then
do return R.num("3") end
end
if (R.bin("==",v440,"+") or R.bin("==",v440,"-")) then
do return R.num("4") end
end
if ((R.bin("==",v440,"*") or R.bin("==",v440,"/")) or R.bin("==",v440,"%")) then
do return R.num("5") end
end
do return R.num("0") end

end
return R.None
end end
error("no matching clause for prec") end)
v352["prec"] = v370
v371 = R.fn("parse_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v441 = R.patternArg(A,K,0,"ps")

do
local v442 = R.list()
while R.bin("!=",R.call(v357,v441),"eof") do
if R.bin("==",R.call(v357,v441),"nl") then
R.call(v360,v441)
elseif R.bin("==",R.call(v357,v441),"doc") then
R.call(v368,v441,R.call(v366,R.get(R.call(v355,v441),R.num("1"))))
R.call(v360,v441)
else
R.call(P["push_back"],v442,R.call(v393,v441))
R.call(v369,v441)
end
end
do return v442 end

end
return R.None
end end
error("no matching clause for parse_program") end)
v352["parse_program"] = v371
v372 = R.fn("parse_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v443 = R.patternArg(A,K,0,"ps")

do
R.call(v364,v443,"nl")
R.call(v364,v443,"indent")
local v444 = R.list()
while (R.bin("!=",R.call(v357,v443),"dedent") and R.bin("!=",R.call(v357,v443),"eof")) do
if R.bin("==",R.call(v357,v443),"nl") then
R.call(v360,v443)
elseif R.bin("==",R.call(v357,v443),"doc") then
R.call(v368,v443,R.call(v366,R.get(R.call(v355,v443),R.num("1"))))
R.call(v360,v443)
else
R.call(P["push_back"],v444,R.call(v393,v443))
R.call(v369,v443)
end
end
R.call(v364,v443,"dedent")
do return v444 end

end
return R.None
end end
error("no matching clause for parse_block") end)
v352["parse_block"] = v372
v373 = R.fn("parse_if",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v445 = R.patternArg(A,K,0,"ps")

do
R.call(v360,v445)
local v446 = R.list()
local v447 = R.call(v394,v445)
R.call(v363,v445,":")
local v448 = R.call(v372,v445)
R.call(P["push_back"],v446,R.list(v447,v448))
while R.bin("==",R.call(v356,v445),"elif") do
R.call(v360,v445)
local v449 = R.call(v394,v445)
R.call(v363,v445,":")
local v450 = R.call(v372,v445)
R.call(P["push_back"],v446,R.list(v449,v450))
end
local v451 = R.list()
if R.bin("==",R.call(v356,v445),"else") then
R.call(v360,v445)
R.call(v363,v445,":")
v451 = R.assign(v451,R.call(v372,v445))
end
do return R.list("if",v446,v451) end

end
return R.None
end end
error("no matching clause for parse_if") end)
v352["parse_if"] = v373
v374 = R.fn("parse_while",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v452 = R.patternArg(A,K,0,"ps")

do
R.call(v360,v452)
local v453 = R.call(v394,v452)
R.call(v363,v452,":")
local v454 = R.call(v372,v452)
do return R.list("while",v453,v454) end

end
return R.None
end end
error("no matching clause for parse_while") end)
v352["parse_while"] = v374
v375 = R.fn("parse_pattern_multi",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v455 = R.patternArg(A,K,0,"ps")

do
local v456 = R.call(v378,v455)
if (not R.call(v361,v455,",")) then
do return v456 end
end
local v457 = R.list(v456)
while true do
R.call(P["push_back"],v457,R.call(v378,v455))
if (not R.call(v361,v455,",")) then
break
end
end
do return R.list("ptuple",v457) end

end
return R.None
end end
error("no matching clause for parse_pattern_multi") end)
v352["parse_pattern_multi"] = v375
v376 = R.fn("parse_for",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v458 = R.patternArg(A,K,0,"ps")
local v459 = R.patternArg(A,K,1,"kind")

do
R.call(v360,v458)
local v460 = R.call(v375,v458)
R.call(v363,v458,"in")
local v461 = R.call(v394,v458)
R.call(v363,v458,":")
local v462 = R.call(v372,v458)
if R.bin("==",v459,"efor") then
do return R.list("for",v460,v461,v462,true) end
end
do return R.list("for",v460,v461,v462,false) end

end
return R.None
end end
error("no matching clause for parse_for") end)
v352["parse_for"] = v376
v377 = R.fn("parse_map_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","typ"},false,false) then
local v463 = R.patternArg(A,K,0,"ps")
local v464 = R.patternArg(A,K,1,"typ")

do
local v465 = R.list()
local v466 = R.list()
if (not R.call(v361,v463,"}")) then
while true do
local v467 = R.call(v355,v463)
local v468 = R.get(v467,R.num("0"))
local v469 = R.get(v467,R.num("1"))
if R.bin("==",v468,"atom") then
R.call(v360,v463)
local v470 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v469,R.num("2"),R.call(P["len"],v469))
R.call(P["push_back"],v465,R.list("atom",v470))
if R.call(v361,v463,":") then
R.call(P["push_back"],v466,R.call(v378,v463))
else
R.call(P["push_back"],v466,R.list("pvar",v470))
end
elseif R.bin("==",v468,"str") then
R.call(v360,v463)
R.call(P["push_back"],v465,R.list("str",v469))
R.call(v363,v463,":")
R.call(P["push_back"],v466,R.call(v378,v463))
elseif R.bin("==",v469,"[") then
R.call(v360,v463)
local v471 = R.call(v394,v463)
R.call(v363,v463,"]")
R.call(v363,v463,":")
R.call(P["push_back"],v465,v471)
R.call(P["push_back"],v466,R.call(v378,v463))
elseif R.bin("==",v468,"name") then
R.call(v360,v463)
R.call(P["push_back"],v465,R.list("atom",v469))
if R.call(v361,v463,":") then
R.call(P["push_back"],v466,R.call(v378,v463))
else
R.call(P["push_back"],v466,R.list("pvar",v469))
end
else
R.call(v354,R.bin("+","bad map pattern key ",v469))
break
end
if (not R.call(v361,v463,",")) then
R.call(v363,v463,"}")
break
end
end
end
do return R.list("pmap",v464,v465,v466) end

end
return R.None
end end
error("no matching clause for parse_map_pattern") end)
v352["parse_map_pattern"] = v377
v378 = R.fn("parse_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v472 = R.patternArg(A,K,0,"ps")

do
local v473 = R.call(v355,v472)
local v474 = R.get(v473,R.num("0"))
local v475 = R.get(v473,R.num("1"))
if R.bin("==",v475,"{") then
R.call(v360,v472)
do return R.call(v377,v472,"") end
end
if ((R.bin("==",v474,"name") and R.bin("==",R.call(v358,v472),"%")) and R.bin("==",R.get(R.call(v359,v472,R.num("2")),R.num("1")),"{")) then
R.call(v360,v472)
R.call(v360,v472)
R.call(v360,v472)
do return R.call(v377,v472,v475) end
end
if R.bin("==",v475,"_") then
R.call(v360,v472)
do return R.list("pwild") end
end
if R.bin("==",v474,"num") then
R.call(v360,v472)
do return R.list("plit",R.list("num",v475)) end
end
if R.bin("==",v475,"^") then
R.call(v360,v472)
local v476 = R.call(v356,v472)
R.call(v360,v472)
do return R.list("plit",R.list("var",v476)) end
end
if R.bin("==",v475,"$") then
R.call(v360,v472)
local v477 = R.call(v356,v472)
R.call(v360,v472)
do return R.list("plit",R.list("var",v477)) end
end
if ((R.bin("==",v474,"name") and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v475,R.num("1"),R.num("1")),"$")) and R.bin(">",R.call(P["len"],v475),R.num("1"))) then
R.call(v360,v472)
do return R.list("plit",R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v475,R.num("2"),R.call(P["len"],v475)))) end
end
if R.bin("==",v474,"str") then
R.call(v360,v472)
if ((R.bin("==",R.call(v356,v472),"<>") or R.bin("==",R.call(v356,v472),"+")) or R.bin("==",R.call(v356,v472),"..")) then
R.call(v360,v472)
do return R.list("pprefix",R.list("str",v475),R.call(v378,v472)) end
end
do return R.list("plit",R.list("str",v475)) end
end
if R.bin("==",v474,"atom") then
R.call(v360,v472)
local v478 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v475,R.num("2"),R.call(P["len"],v475))
do return R.list("plit",R.list("atom",v478)) end
end
if (R.bin("==",v475,"true") or R.bin("==",v475,"false")) then
R.call(v360,v472)
do return R.list("plit",R.list("bool",v475)) end
end
if R.bin("==",v475,"None") then
R.call(v360,v472)
do return R.list("plit",R.list("none")) end
end
if R.bin("==",v475,"[") then
R.call(v360,v472)
local v479 = R.list()
local v480 = R.list()
if (not R.call(v361,v472,"]")) then
while true do
R.call(P["push_back"],v479,R.call(v378,v472))
if R.call(v361,v472,"|") then
v480 = R.assign(v480,R.list(R.call(v378,v472)))
R.call(v363,v472,"]")
break
end
if (not R.call(v361,v472,",")) then
R.call(v363,v472,"]")
break
end
end
end
do return R.list("plist",v479,v480) end
end
if R.bin("==",v475,"(") then
R.call(v360,v472)
local v481 = R.list()
if (not R.call(v361,v472,")")) then
while true do
R.call(P["push_back"],v481,R.call(v378,v472))
if (not R.call(v361,v472,",")) then
R.call(v363,v472,")")
break
end
end
end
do return R.list("ptuple",v481) end
end
if R.bin("==",v474,"name") then
R.call(v360,v472)
if R.bin("==",R.call(v356,v472),"(") then
R.call(v360,v472)
local v482 = R.list()
if (not R.call(v361,v472,")")) then
while true do
R.call(P["push_back"],v482,R.call(v378,v472))
if (not R.call(v361,v472,",")) then
R.call(v363,v472,")")
break
end
end
end
do return R.list("ptag",v475,v482) end
end
do return R.list("pvar",v475) end
end
R.call(v354,R.bin("+","bad pattern token ",v475))
do return R.list("pwild") end

end
return R.None
end end
error("no matching clause for parse_pattern") end)
v352["parse_pattern"] = v378
v379 = R.fn("read_annotation",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","mode"},false,false) then
local v483 = R.patternArg(A,K,0,"ps")
local v484 = R.patternArg(A,K,1,"mode")

do
local v485 = R.list()
local v486 = R.num("0")
while true do
local v487 = R.call(v355,v483)
local v488 = R.get(v487,R.num("0"))
local v489 = R.get(v487,R.num("1"))
if (((R.bin("==",v488,"eof") or R.bin("==",v488,"nl")) or R.bin("==",v488,"indent")) or R.bin("==",v488,"dedent")) then
break
end
if R.bin("==",v486,R.num("0")) then
if (R.bin("==",v484,"param") and ((R.bin("==",v489,",") or R.bin("==",v489,")")) or R.bin("==",v489,"\\\\"))) then
break
end
if (R.bin("==",v484,"closure_param") and ((R.bin("==",v489,",") or R.bin("==",v489,"|")) or R.bin("==",v489,")"))) then
break
end
if (R.bin("==",v484,"return") and (R.bin("==",v489,"=") or R.bin("==",v489,"when"))) then
break
end
if (R.bin("==",v484,"decl") and (R.bin("==",v489,"=") or R.bin("==",v489,":="))) then
break
end
end
if ((R.bin("==",v489,"(") or R.bin("==",v489,"[")) or R.bin("==",v489,"{")) then
v486 = R.assign(v486,R.bin("+",v486,R.num("1")))
elseif ((R.bin("==",v489,")") or R.bin("==",v489,"]")) or R.bin("==",v489,"}")) then
v486 = R.assign(v486,R.bin("-",v486,R.num("1")))
end
R.call(P["push_back"],v485,v489)
R.call(v360,v483)
end
do return v485 end

end
return R.None
end end
error("no matching clause for read_annotation") end)
v352["read_annotation"] = v379
v380 = R.fn("parse_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","closing"},false,false) then
local v490 = R.patternArg(A,K,0,"ps")
local v491 = R.patternArg(A,K,1,"closing")

do
R.call(v363,v490,"(")
local v492 = R.list()
local v493 = R.list()
local v494 = R.list()
local v495 = R.list()
local v496 = R.num("0")
if (not R.call(v361,v490,")")) then
while true do
if (R.bin("==",R.call(v356,v490),"*") or R.bin("==",R.call(v356,v490),"**")) then
local v497 = R.call(v356,v490)
R.call(v360,v490)
local v498 = R.call(v378,v490)
if R.call(v361,v490,":") then
v498 = R.assign(v498,R.list("pann",v498,R.call(v379,v490,"param")))
end
if R.bin("==",v497,"**") then
v495 = R.assign(v495,v498)
else
v494 = R.assign(v494,v498)
end
else
R.call(P["push_back"],v492,R.call(v378,v490))
R.call(P["push_back"],v493,R.list())
if R.call(v361,v490,":") then
local v499 = R.call(v379,v490,"param")
local v500 = v496
while R.bin("<",v500,R.call(P["len"],v492)) do
R.set(v492,v500,R.list("pann",R.get(v492,v500),v499))
v500 = R.assign(v500,R.bin("+",v500,R.num("1")))
end
v496 = R.assign(v496,R.call(P["len"],v492))
end
if R.call(v361,v490,"\\\\") then
R.set(v493,R.bin("-",R.call(P["len"],v493),R.num("1")),R.list(R.call(v394,v490)))
end
end
if (not R.call(v361,v490,",")) then
R.call(v363,v490,v491)
break
end
end
end
do return R.list(v492,v493,v494,v495) end

end
return R.None
end end
error("no matching clause for parse_params") end)
v352["parse_params"] = v380
v381 = R.fn("parse_closure_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v501 = R.patternArg(A,K,0,"ps")

do
local v502 = R.list()
local v503 = R.list()
local v504 = R.list()
if R.bin("==",R.call(v356,v501),"|") then
R.call(v360,v501)
do return R.list(v502,v503,v504) end
end
while true do
if (R.bin("==",R.call(v356,v501),"*") or R.bin("==",R.call(v356,v501),"**")) then
local v505 = R.call(v356,v501)
R.call(v360,v501)
local v506 = R.call(v378,v501)
if R.bin("==",v505,"**") then
v504 = R.assign(v504,v506)
else
v503 = R.assign(v503,v506)
end
else
local v507 = R.call(v378,v501)
if R.call(v361,v501,":") then
v507 = R.assign(v507,R.list("pann",v507,R.call(v379,v501,"closure_param")))
end
R.call(P["push_back"],v502,v507)
end
if (not R.call(v361,v501,",")) then
R.call(v363,v501,"|")
break
end
end
do return R.list(v502,v503,v504) end

end
return R.None
end end
error("no matching clause for parse_closure_params") end)
v352["parse_closure_params"] = v381
v382 = R.fn("parse_clause_generics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v508 = R.patternArg(A,K,0,"ps")

do
local v509 = R.list()
while R.bin("==",R.call(v356,v508),"'") do
R.call(v360,v508)
local v510 = R.call(v356,v508)
R.call(v360,v508)
R.call(P["push_back"],v509,R.bin("+","'",v510))
end
do return v509 end

end
return R.None
end end
error("no matching clause for parse_clause_generics") end)
v352["parse_clause_generics"] = v382
v383 = R.fn("parse_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","decorators","doc"},false,false) then
local v511 = R.patternArg(A,K,0,"ps")
local v512 = R.patternArg(A,K,1,"decorators")
local v513 = R.patternArg(A,K,2,"doc")

do
local v514 = R.call(v356,v511)
R.call(v360,v511)
local v515 = R.call(v356,v511)
R.call(v360,v511)
local v516 = R.list()
while true do
local v517 = R.call(v382,v511)
if R.bin("!=",R.call(v356,v511),"(") then
R.call(v354,"expected function parameters")
break
end
local v518 = R.call(v380,v511,")")
local v519 = R.get(v518,R.num("0"))
local v520 = R.get(v518,R.num("1"))
local v521 = R.get(v518,R.num("2"))
local v522 = R.get(v518,R.num("3"))
local v523 = R.list()
if R.call(v361,v511,":") then
v523 = R.assign(v523,R.call(v379,v511,"return"))
end
local v524 = R.list()
if R.call(v361,v511,"when") then
v524 = R.assign(v524,R.list(R.call(v394,v511)))
end
R.call(v363,v511,"=")
local v525 = R.call(v372,v511)
R.call(P["push_back"],v516,R.list(v519,v520,v524,v525,v523,v517,v521,v522))
if (((R.bin("==",R.call(v356,v511),"fun") or R.bin("==",R.call(v356,v511),"op")) and R.bin("==",R.call(v356,v511),v514)) and R.bin("==",R.call(v358,v511),v515)) then
R.call(v360,v511)
R.call(v360,v511)
else
break
end
end
do return R.list(v514,v515,v516,v512,v513) end

end
return R.None
end end
error("no matching clause for parse_function") end)
v352["parse_function"] = v383
v384 = R.fn("parse_typedef",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v526 = R.patternArg(A,K,0,"ps")

do
R.call(v360,v526)
local v527 = R.call(v356,v526)
R.call(v360,v526)
local v528 = R.list()
while R.bin("==",R.call(v356,v526),"'") do
R.call(v360,v526)
R.call(P["push_back"],v528,R.bin("+","'",R.call(v356,v526)))
R.call(v360,v526)
end
R.call(v363,v526,"=")
local v529 = R.call(v379,v526,"typedef")
R.call(v365,v526)
do return R.list("typedef",v527,v528,v529) end

end
return R.None
end end
error("no matching clause for parse_typedef") end)
v352["parse_typedef"] = v384
v385 = R.fn("parse_use",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v530 = R.patternArg(A,K,0,"ps")

do
R.call(v360,v530)
local v531 = R.list(R.list("name",R.call(v356,v530)))
R.call(v360,v530)
while true do
if R.bin("==",R.call(v356,v530),"...") then
R.call(v360,v530)
R.call(P["push_back"],v531,R.list("all"))
break
end
if (not R.call(v361,v530,".")) then
break
end
if R.bin("==",R.call(v356,v530),"...") then
R.call(v360,v530)
R.call(P["push_back"],v531,R.list("all"))
break
end
if R.call(v361,v530,"{") then
local v532 = R.list()
if (not R.call(v361,v530,"}")) then
while true do
R.call(P["push_back"],v532,R.call(v356,v530))
R.call(v360,v530)
if (not R.call(v361,v530,",")) then
R.call(v363,v530,"}")
break
end
end
end
R.call(P["push_back"],v531,R.list("group",v532))
break
end
R.call(P["push_back"],v531,R.list("name",R.call(v356,v530)))
R.call(v360,v530)
end
R.call(v365,v530)
do return R.list("use",v531) end

end
return R.None
end end
error("no matching clause for parse_use") end)
v352["parse_use"] = v385
v386 = R.fn("parse_mod",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v533 = R.patternArg(A,K,0,"ps")

do
R.call(v360,v533)
local v534 = R.call(v356,v533)
R.call(v360,v533)
R.call(v363,v533,":")
local v535 = R.call(v372,v533)
do return R.list("mod",v534,v535) end

end
return R.None
end end
error("no matching clause for parse_mod") end)
v352["parse_mod"] = v386
v387 = R.fn("label_active",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","name"},false,false) then
local v536 = R.patternArg(A,K,0,"ps")
local v537 = R.patternArg(A,K,1,"name")

do
if R.bin("<",R.call(P["len"],v536),R.num("4")) then
do return false end
end
for v538 in R.iter(R.get(v536,R.num("3"))) do
if true then
local v539 = v538

if R.bin("==",v539,v537) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_active") end)
v352["label_active"] = v387
v388 = R.fn("scan_top_assign",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","want"},false,false) then
local v540 = R.patternArg(A,K,0,"ps")
local v541 = R.patternArg(A,K,1,"want")

do
local v542 = R.get(v540,R.num("0"))
local v543 = R.get(v540,R.num("1"))
local v544 = R.num("0")
while R.bin("<",v543,R.call(P["len"],v542)) do
local v545 = R.get(v542,v543)
local v546 = R.get(v545,R.num("0"))
local v547 = R.get(v545,R.num("1"))
if (((R.bin("==",v546,"nl") or R.bin("==",v546,"eof")) or R.bin("==",v546,"indent")) or R.bin("==",v546,"dedent")) then
do return false end
end
if (R.bin("==",v544,R.num("0")) and R.bin("==",v547,v541)) then
do return true end
end
if ((R.bin("==",v547,"(") or R.bin("==",v547,"[")) or R.bin("==",v547,"{")) then
v544 = R.assign(v544,R.bin("+",v544,R.num("1")))
elseif ((R.bin("==",v547,")") or R.bin("==",v547,"]")) or R.bin("==",v547,"}")) then
v544 = R.assign(v544,R.bin("-",v544,R.num("1")))
end
v543 = R.assign(v543,R.bin("+",v543,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_top_assign") end)
v352["scan_top_assign"] = v388
v389 = R.fn("parse_arg_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v548 = R.patternArg(A,K,0,"ps")

do
local v549 = R.list()
if R.call(v361,v548,")") then
do return v549 end
end
while true do
if R.call(v361,v548,"*") then
R.call(P["push_back"],v549,R.list("spread",R.call(v394,v548)))
elseif R.call(v361,v548,"**") then
R.call(P["push_back"],v549,R.list("kwspread",R.call(v394,v548)))
elseif (R.bin("==",R.call(v357,v548),"name") and R.bin("==",R.call(v358,v548),"=")) then
local v550 = R.call(v356,v548)
R.call(v360,v548)
R.call(v360,v548)
R.call(P["push_back"],v549,R.list("named",v550,R.call(v394,v548)))
else
R.call(P["push_back"],v549,R.call(v394,v548))
end
if R.call(v361,v548,",") then
if R.call(v361,v548,")") then
break
end
else
R.call(v363,v548,")")
break
end
end
do return v549 end

end
return R.None
end end
error("no matching clause for parse_arg_list") end)
v352["parse_arg_list"] = v389
v390 = R.fn("parse_decorator_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v551 = R.patternArg(A,K,0,"ps")

do
local v552 = R.call(v355,v551)
R.call(v360,v551)
local v553 = R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.get(v552,R.num("1")),R.num("2"),R.call(P["len"],R.get(v552,R.num("1")))))
if R.bin("==",R.call(v356,v551),"(") then
R.call(v360,v551)
v553 = R.assign(v553,R.list("call",v553,R.call(v389,v551)))
end
do return v553 end

end
return R.None
end end
error("no matching clause for parse_decorator_expr") end)
v352["parse_decorator_expr"] = v390
v391 = R.fn("scan_send",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v554 = R.patternArg(A,K,0,"ps")

do
local v555 = R.get(v554,R.num("0"))
local v556 = R.get(v554,R.num("1"))
local v557 = R.num("0")
local v558 = true
while R.bin("<",v556,R.call(P["len"],v555)) do
local v559 = R.get(v555,v556)
local v560 = R.get(v559,R.num("0"))
local v561 = R.get(v559,R.num("1"))
if (((R.bin("==",v560,"nl") or R.bin("==",v560,"eof")) or R.bin("==",v560,"indent")) or R.bin("==",v560,"dedent")) then
do return false end
end
if R.bin("==",v557,R.num("0")) then
if (R.bin("==",v561,":=") or R.bin("==",v561,"=")) then
do return false end
end
if R.bin("==",v561,"<-") then
if v558 then
do return false end
end
local v562 = R.get(R.get(v555,R.bin("-",v556,R.num("1"))),R.num("1"))
if ((R.bin("!=",R.call(v370,v562),R.num("0")) or R.bin("==",v562,"not")) or R.bin("==",v562,"!")) then
do local unused = R["None"] end
else
do return true end
end
end
end
if ((R.bin("==",v561,"(") or R.bin("==",v561,"[")) or R.bin("==",v561,"{")) then
v557 = R.assign(v557,R.bin("+",v557,R.num("1")))
elseif ((R.bin("==",v561,")") or R.bin("==",v561,"]")) or R.bin("==",v561,"}")) then
v557 = R.assign(v557,R.bin("-",v557,R.num("1")))
end
v558 = R.assign(v558,false)
v556 = R.assign(v556,R.bin("+",v556,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_send") end)
v352["scan_send"] = v391
v392 = R.fn("parse_select",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v563 = R.patternArg(A,K,0,"ps")

do
R.call(v360,v563)
R.call(v363,v563,":")
R.call(v364,v563,"nl")
R.call(v364,v563,"indent")
local v564 = R.list()
while (R.bin("!=",R.call(v357,v563),"dedent") and R.bin("!=",R.call(v357,v563),"eof")) do
if R.bin("==",R.call(v357,v563),"nl") then
R.call(v360,v563)
elseif R.bin("==",R.call(v356,v563),"default") then
R.call(v360,v563)
R.call(v363,v563,":")
local v565 = R.call(v372,v563)
R.call(P["push_back"],v564,R.list("default",v565))
else
R.call(v363,v563,"case")
if (R.bin("==",R.call(v357,v563),"name") and R.bin("==",R.call(v358,v563),":=")) then
local v566 = R.call(v356,v563)
R.call(v360,v563)
R.call(v360,v563)
local v567 = R.call(v394,v563)
R.call(v363,v563,":")
local v568 = R.call(v372,v563)
R.call(P["push_back"],v564,R.list("recv",v566,R.get(v567,R.num("1")),v568))
else
local v569 = R.call(v394,v563)
if R.bin("==",R.call(v356,v563),"<-") then
R.call(v360,v563)
local v570 = R.call(v394,v563)
R.call(v363,v563,":")
local v571 = R.call(v372,v563)
R.call(P["push_back"],v564,R.list("send",v569,v570,v571))
else
R.call(v363,v563,":")
local v572 = R.call(v372,v563)
if R.bin("==",R.get(v569,R.num("0")),"receive") then
R.call(P["push_back"],v564,R.list("recv","",R.get(v569,R.num("1")),v572))
else
R.call(v354,"invalid select case")
end
end
end
end
end
R.call(v364,v563,"dedent")
do return R.list("select",v564) end

end
return R.None
end end
error("no matching clause for parse_select") end)
v352["parse_select"] = v392
v393 = R.fn("parse_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v573 = R.patternArg(A,K,0,"ps")

do
local v574 = R.call(v355,v573)
local v575 = R.get(v574,R.num("1"))
local v576 = R.call(v367,v573)
local v577 = R.list()
if ((R.bin("==",R.get(v574,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v575),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v575,R.num("1"),R.num("1")),"@")) then
while ((R.bin("==",R.call(v357,v573),"atom") and R.bin(">",R.call(P["len"],R.call(v356,v573)),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.call(v356,v573),R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v577,R.call(v390,v573))
if R.call(v361,v573,";") then
do local unused = R["None"] end
end
while R.bin("==",R.call(v357,v573),"nl") do
R.call(v360,v573)
end
end
if (R.bin("==",R.call(v356,v573),"fun") or R.bin("==",R.call(v356,v573),"op")) then
do return R.call(v383,v573,v577,v576) end
end
if (R.bin("==",R.call(v357,v573),"name") and R.bin("==",R.call(v358,v573),":=")) then
local v578 = R.call(v356,v573)
R.call(v360,v573)
R.call(v360,v573)
local v579 = R.call(v394,v573)
R.call(v365,v573)
do return R.list("decl",v578,R.list("decorate",v577,v579)) end
end
R.call(v354,"expected function or declaration after decorator")
end
if R.bin("==",v575,"use") then
do return R.call(v385,v573) end
end
if R.bin("==",v575,"typedef") then
do return R.call(v384,v573) end
end
if R.bin("==",v575,"select") then
do return R.call(v392,v573) end
end
if R.bin("==",v575,"mod") then
do return R.call(v386,v573) end
end
if (R.bin("==",v575,"fun") or R.bin("==",v575,"op")) then
do return R.call(v383,v573,v577,v576) end
end
if R.bin("==",v575,"yield") then
R.call(v360,v573)
if R.bin("==",R.call(v357,v573),"nl") then
R.call(v364,v573,"nl")
do return R.list("yield",R.list("none")) end
end
local v580 = R.call(v394,v573)
R.call(v365,v573)
do return R.list("yield",v580) end
end
if R.bin("==",v575,"go") then
R.call(v360,v573)
local v581 = R.call(v394,v573)
R.call(v365,v573)
do return R.list("go",v581) end
end
if (((R.bin("==",R.get(v574,R.num("0")),"name") or R.bin("==",v575,"block")) and R.bin("==",R.call(v358,v573),":")) and R.bin("==",R.get(R.call(v359,v573,R.num("2")),R.num("0")),"nl")) then
local v582 = v575
R.call(v360,v573)
R.call(v360,v573)
if R.bin("<",R.call(P["len"],v573),R.num("4")) then
R.call(P["push_back"],v573,R.list())
end
R.call(P["push_back"],R.get(v573,R.num("3")),v582)
local v583 = R.call(v372,v573)
R.call(P["remove"],R.get(v573,R.num("3")),R.bin("-",R.call(P["len"],R.get(v573,R.num("3"))),R.num("1")))
do return R.list("labeled",v582,v583) end
end
if R.bin("==",v575,"if") then
do return R.call(v373,v573) end
end
if R.bin("==",v575,"while") then
do return R.call(v374,v573) end
end
if (R.bin("==",v575,"for") or R.bin("==",v575,"efor")) then
do return R.call(v376,v573,v575) end
end
if R.bin("==",v575,"return") then
R.call(v360,v573)
if R.bin("==",R.call(v357,v573),"nl") then
R.call(v364,v573,"nl")
do return R.list("return",R.list("none")) end
end
local v584 = R.call(v394,v573)
R.call(v365,v573)
do return R.list("return",v584) end
end
if R.bin("==",v575,"break") then
R.call(v360,v573)
if R.bin("==",R.call(v357,v573),"nl") then
R.call(v364,v573,"nl")
do return R.list("break") end
end
local v585 = R.call(v355,v573)
if ((R.bin("==",R.get(v585,R.num("0")),"name") and R.bin("==",R.get(R.call(v359,v573,R.num("1")),R.num("0")),"nl")) and R.call(v387,v573,R.get(v585,R.num("1")))) then
R.call(v360,v573)
R.call(v365,v573)
do return R.list("break_label",R.get(v585,R.num("1"))) end
end
local v586 = R.call(v394,v573)
R.call(v365,v573)
do return R.list("break_value",v586) end
end
if (R.bin("==",R.get(v574,R.num("0")),"name") and R.bin("==",R.call(v358,v573),":=")) then
R.call(v360,v573)
R.call(v360,v573)
local v587 = R.call(v394,v573)
R.call(v365,v573)
do return R.list("decl",v575,v587) end
end
if R.call(v391,v573) then
local v588 = R.call(v394,v573)
R.call(v363,v573,"<-")
local v589 = R.call(v394,v573)
R.call(v365,v573)
do return R.list("send",v588,v589) end
end
if (R.bin("==",R.get(v574,R.num("0")),"name") and R.bin("==",R.call(v358,v573),":")) then
R.call(v360,v573)
R.call(v360,v573)
local v590 = R.call(v379,v573,"decl")
if R.bin("==",R.call(P["len"],v590),R.num("0")) then
R.call(v354,"empty type annotation")
end
if ((not R.call(v361,v573,"=")) and (not R.call(v361,v573,":="))) then
R.call(v354,"expected = after type annotation")
end
local v591 = R.call(v394,v573)
if ((R.bin(">",R.call(P["len"],v590),R.num("0")) and R.bin("==",R.get(v591,R.num("0")),"maplit")) and R.bin("==",R.get(v591,R.num("1")),"")) then
R.set(v591,R.num("1"),R.get(v590,R.num("0")))
end
R.call(v365,v573)
do return R.list("decl_typed",v575,v590,v591) end
end
if R.call(v388,v573,":=") then
local v592 = R.call(v375,v573)
R.call(v363,v573,":=")
local v593 = R.call(v394,v573)
R.call(v365,v573)
do return R.list("destructure",v592,v593) end
end
local v594 = R.call(v394,v573)
if R.bin("==",R.call(v356,v573),"=") then
R.call(v360,v573)
local v595 = R.call(v394,v573)
R.call(v365,v573)
do return R.list("assign",v594,v595) end
end
R.call(v365,v573)
do return R.list("expr",v594) end

end
return R.None
end end
error("no matching clause for parse_statement") end)
v352["parse_statement"] = v393
v394 = R.fn("parse_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v596 = R.patternArg(A,K,0,"ps")

do
do return R.call(v395,v596,R.num("1")) end

end
return R.None
end end
error("no matching clause for parse_expr") end)
v352["parse_expr"] = v394
v395 = R.fn("parse_binary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","minp"},false,false) then
local v597 = R.patternArg(A,K,0,"ps")
local v598 = R.patternArg(A,K,1,"minp")

do
local v599 = R.call(v396,v597)
while true do
local v600 = R.call(v356,v597)
local v601 = R.call(v370,v600)
if (R.bin("==",v601,R.num("0")) or R.bin("<",v601,v598)) then
break
end
R.call(v360,v597)
local v602 = R.call(v395,v597,R.bin("+",v601,R.num("1")))
v599 = R.assign(v599,R.list("binary",v600,v599,v602))
end
do return v599 end

end
return R.None
end end
error("no matching clause for parse_binary") end)
v352["parse_binary"] = v395
v396 = R.fn("parse_unary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v603 = R.patternArg(A,K,0,"ps")

do
local v604 = R.call(v356,v603)
if ((R.bin("==",v604,"-") or R.bin("==",v604,"not")) or R.bin("==",v604,"!")) then
R.call(v360,v603)
do return R.list("unary",v604,R.call(v396,v603)) end
end
if R.bin("==",v604,"<-") then
R.call(v360,v603)
do return R.list("receive",R.call(v397,v603)) end
end
do return R.call(v397,v603) end

end
return R.None
end end
error("no matching clause for parse_unary") end)
v352["parse_unary"] = v396
v397 = R.fn("parse_postfix",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v605 = R.patternArg(A,K,0,"ps")

do
local v606 = R.call(v404,v605)
while true do
if R.bin("==",R.call(v356,v605),"(") then
R.call(v360,v605)
local v607 = R.call(v389,v605)
v606 = R.assign(v606,R.list("call",v606,v607))
elseif R.bin("==",R.call(v356,v605),".") then
R.call(v360,v605)
local v608 = R.call(v356,v605)
R.call(v360,v605)
v606 = R.assign(v606,R.list("field",v606,v608))
elseif R.bin("==",R.call(v356,v605),"[") then
R.call(v360,v605)
local v609 = R.call(v394,v605)
R.call(v363,v605,"]")
v606 = R.assign(v606,R.list("index",v606,v609))
elseif R.bin("==",R.call(v356,v605),"?") then
R.call(v360,v605)
v606 = R.assign(v606,R.list("propagate",v606))
else
break
end
end
do return v606 end

end
return R.None
end end
error("no matching clause for parse_postfix") end)
v352["parse_postfix"] = v397
v398 = R.fn("parse_map_entries",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","map_keys","vals"},false,false) then
local v610 = R.patternArg(A,K,0,"ps")
local v611 = R.patternArg(A,K,1,"map_keys")
local v612 = R.patternArg(A,K,2,"vals")

do
while (not R.call(v361,v610,"}")) do
local v613 = R.call(v355,v610)
local v614 = R.get(v613,R.num("0"))
local v615 = R.get(v613,R.num("1"))
if R.bin("==",v614,"atom") then
R.call(v360,v610)
local v616 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v615,R.num("2"),R.call(P["len"],v615))
R.call(P["push_back"],v611,R.list("atom",v616))
if R.call(v361,v610,":") then
R.call(P["push_back"],v612,R.call(v394,v610))
else
R.call(P["push_back"],v612,R.list("var",v616))
end
elseif R.bin("==",v614,"str") then
R.call(v360,v610)
R.call(P["push_back"],v611,R.list("str",v615))
R.call(v363,v610,":")
R.call(P["push_back"],v612,R.call(v394,v610))
elseif R.bin("==",v615,"[") then
R.call(v360,v610)
local v617 = R.call(v394,v610)
R.call(v363,v610,"]")
R.call(v363,v610,":")
R.call(P["push_back"],v611,v617)
R.call(P["push_back"],v612,R.call(v394,v610))
elseif R.bin("==",v614,"name") then
R.call(v360,v610)
R.call(P["push_back"],v611,R.list("atom",v615))
R.call(v363,v610,":")
R.call(P["push_back"],v612,R.call(v394,v610))
else
R.call(v354,R.bin("+","bad map key ",v615))
break
end
if (not R.call(v361,v610,",")) then
R.call(v363,v610,"}")
break
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_map_entries") end)
v352["parse_map_entries"] = v398
v399 = R.fn("parse_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v618 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v357,v618),"nl") then
do return R.list(R.call(v372,v618),true) end
end
local v619 = R.call(v394,v618)
do return R.list(R.list(R.list("expr",v619)),false) end

end
return R.None
end end
error("no matching clause for parse_branch_body") end)
v352["parse_branch_body"] = v399
v400 = R.fn("parse_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v620 = R.patternArg(A,K,0,"ps")

do
R.call(v360,v620)
local v621 = R.list()
local v622 = R.call(v394,v620)
R.call(v363,v620,":")
local v623 = R.call(v399,v620)
R.call(P["push_back"],v621,R.list(v622,R.get(v623,R.num("0"))))
local v624 = R.get(v623,R.num("1"))
while R.bin("==",R.call(v356,v620),"elif") do
R.call(v360,v620)
local v625 = R.call(v394,v620)
R.call(v363,v620,":")
local v626 = R.call(v399,v620)
R.call(P["push_back"],v621,R.list(v625,R.get(v626,R.num("0"))))
v624 = R.assign(v624,R.get(v626,R.num("1")))
end
local v627 = R.list()
if R.bin("==",R.call(v356,v620),"else") then
R.call(v360,v620)
R.call(v363,v620,":")
local v628 = R.call(v399,v620)
v627 = R.assign(v627,R.get(v628,R.num("0")))
v624 = R.assign(v624,R.get(v628,R.num("1")))
end
if v624 then
R.set(v620,R.num("2"),true)
end
do return R.list("ifexpr",v621,v627) end

end
return R.None
end end
error("no matching clause for parse_if_expr") end)
v352["parse_if_expr"] = v400
v401 = R.fn("parse_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v629 = R.patternArg(A,K,0,"ps")

do
R.call(v360,v629)
local v630 = R.list(R.call(v394,v629))
while R.call(v361,v629,",") do
R.call(P["push_back"],v630,R.call(v394,v629))
end
R.call(v363,v629,":")
R.call(v364,v629,"nl")
R.call(v364,v629,"indent")
local v631 = R.list()
while (R.bin("!=",R.call(v357,v629),"dedent") and R.bin("!=",R.call(v357,v629),"eof")) do
if R.bin("==",R.call(v357,v629),"nl") then
R.call(v360,v629)
else
local v632 = R.call(v375,v629)
local v633 = R.list()
if R.call(v361,v629,"when") then
v633 = R.assign(v633,R.list(R.call(v394,v629)))
end
R.call(v363,v629,"=>")
local v634 = R.list()
if R.bin("==",R.call(v357,v629),"nl") then
v634 = R.assign(v634,R.call(v372,v629))
elseif (R.bin("==",R.call(v356,v629),"_") and R.bin("==",R.call(v358,v629),"")) then
R.call(v360,v629)
R.call(v364,v629,"nl")
else
local v635 = R.call(v394,v629)
v634 = R.assign(v634,R.list(R.list("expr",v635)))
R.call(v365,v629)
end
R.call(P["push_back"],v631,R.list(v632,v633,v634))
end
end
R.call(v364,v629,"dedent")
R.set(v629,R.num("2"),true)
do return R.list("matchexpr",v630,v631) end

end
return R.None
end end
error("no matching clause for parse_match_expr") end)
v352["parse_match_expr"] = v401
v402 = R.fn("parse_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v636 = R.patternArg(A,K,0,"ps")
local v637 = R.patternArg(A,K,1,"kind")

do
R.call(v360,v636)
if R.bin("==",v637,"while") then
local v638 = R.call(v394,v636)
R.call(v363,v636,":")
local v639 = R.call(v372,v636)
R.set(v636,R.num("2"),true)
do return R.list("loopexpr","while",v638,R.list(),R.list(),v639) end
end
if (R.bin("==",v637,"for") or R.bin("==",v637,"efor")) then
local v640 = R.call(v375,v636)
R.call(v363,v636,"in")
local v641 = R.call(v394,v636)
R.call(v363,v636,":")
local v642 = R.call(v372,v636)
R.set(v636,R.num("2"),true)
do return R.list("loopexpr",v637,R.list("none"),v640,v641,v642) end
end
R.call(v363,v636,":")
local v643 = R.call(v372,v636)
R.set(v636,R.num("2"),true)
do return R.list("loopexpr","loop",R.list("none"),R.list(),R.list(),v643) end

end
return R.None
end end
error("no matching clause for parse_loop_expr") end)
v352["parse_loop_expr"] = v402
v403 = R.fn("parse_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v644 = R.patternArg(A,K,0,"ps")

do
local v645 = R.list()
if R.call(v361,v644,"}") then
do return v645 end
end
while true do
local v646 = R.call(v355,v644)
local v647 = R.get(v646,R.num("1"))
local v648 = R.list()
while ((R.bin("==",R.get(v646,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v647),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v647,R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v648,R.call(v390,v644))
if R.call(v361,v644,";") then
do local unused = R["None"] end
end
v646 = R.assign(v646,R.call(v355,v644))
v647 = R.assign(v647,R.get(v646,R.num("1")))
end
if R.bin(">",R.call(P["len"],v648),R.num("0")) then
if (R.bin("==",R.get(v646,R.num("0")),"name") and R.bin("==",R.call(v358,v644),":=")) then
R.call(v360,v644)
R.call(v360,v644)
R.call(P["push_back"],v645,R.list("decl",v647,R.list("decorate",v648,R.call(v394,v644))))
else
R.call(v354,"expected decorated declaration in closure")
end
elseif R.bin("==",R.get(v646,R.num("0")),"doc") then
R.call(v360,v644)
elseif R.bin("==",v647,"return") then
R.call(v360,v644)
if (R.bin("==",R.call(v356,v644),"}") or R.bin("==",R.call(v356,v644),";")) then
R.call(P["push_back"],v645,R.list("return",R.list("none")))
else
R.call(P["push_back"],v645,R.list("return",R.call(v394,v644)))
end
elseif R.bin("==",v647,"break") then
R.call(v360,v644)
if (R.bin("==",R.call(v356,v644),"}") or R.bin("==",R.call(v356,v644),";")) then
R.call(P["push_back"],v645,R.list("break"))
else
R.call(P["push_back"],v645,R.list("break_value",R.call(v394,v644)))
end
elseif (R.bin("==",R.get(v646,R.num("0")),"name") and R.bin("==",R.call(v358,v644),":=")) then
R.call(v360,v644)
R.call(v360,v644)
R.call(P["push_back"],v645,R.list("decl",v647,R.call(v394,v644)))
elseif R.call(v391,v644) then
local v649 = R.call(v394,v644)
R.call(v363,v644,"<-")
local v650 = R.call(v394,v644)
R.call(P["push_back"],v645,R.list("send",v649,v650))
else
local v651 = R.call(v394,v644)
if R.bin("==",R.call(v356,v644),"=") then
R.call(v360,v644)
R.call(P["push_back"],v645,R.list("assign",v651,R.call(v394,v644)))
else
R.call(P["push_back"],v645,R.list("expr",v651))
end
end
if R.call(v361,v644,"}") then
break
end
R.call(v363,v644,";")
if R.call(v361,v644,"}") then
break
end
end
do return v645 end

end
return R.None
end end
error("no matching clause for parse_closure_body") end)
v352["parse_closure_body"] = v403
v404 = R.fn("parse_primary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v652 = R.patternArg(A,K,0,"ps")

do
local v653 = R.call(v355,v652)
local v654 = R.get(v653,R.num("0"))
local v655 = R.get(v653,R.num("1"))
if R.bin("==",v655,"if") then
do return R.call(v400,v652) end
end
if R.bin("==",v655,"match") then
do return R.call(v401,v652) end
end
if (((R.bin("==",v655,"loop") or R.bin("==",v655,"while")) or R.bin("==",v655,"for")) or R.bin("==",v655,"efor")) then
do return R.call(v402,v652,v655) end
end
if R.bin("==",v655,"{") then
R.call(v360,v652)
local v656 = R.list()
local v657 = R.list()
R.call(v398,v652,v656,v657)
do return R.list("maplit","",v656,v657) end
end
if ((R.bin("==",v654,"name") and R.bin("==",R.call(v358,v652),"%")) and R.bin("==",R.get(R.call(v359,v652,R.num("2")),R.num("1")),"{")) then
R.call(v360,v652)
R.call(v360,v652)
R.call(v360,v652)
local v658 = R.list()
local v659 = R.list()
R.call(v398,v652,v658,v659)
do return R.list("maplit",v655,v658,v659) end
end
if R.bin("==",v655,"(") then
R.call(v360,v652)
if R.call(v361,v652,")") then
do return R.list("tuple",R.list()) end
end
local v660 = R.call(v394,v652)
if R.call(v361,v652,")") then
do return v660 end
end
R.call(v363,v652,",")
local v661 = R.list(v660)
while true do
if R.call(v361,v652,")") then
break
end
R.call(P["push_back"],v661,R.call(v394,v652))
if R.call(v361,v652,",") then
if R.call(v361,v652,")") then
break
end
else
R.call(v363,v652,")")
break
end
end
do return R.list("tuple",v661) end
end
if R.bin("==",v655,"[") then
R.call(v360,v652)
local v662 = R.list()
if (not R.call(v361,v652,"]")) then
while true do
R.call(P["push_back"],v662,R.call(v394,v652))
if R.call(v361,v652,",") then
if R.call(v361,v652,"]") then
break
end
else
R.call(v363,v652,"]")
break
end
end
end
do return R.list("list",v662) end
end
if (R.bin("==",v655,"|") or R.bin("==",v655,"||")) then
R.call(v360,v652)
local v663 = R.list()
local v664 = R.list()
local v665 = R.list()
if R.bin("==",v655,"|") then
local v666 = R.call(v381,v652)
v663 = R.assign(v663,R.get(v666,R.num("0")))
v664 = R.assign(v664,R.get(v666,R.num("1")))
v665 = R.assign(v665,R.get(v666,R.num("2")))
end
while R.bin("==",R.call(v357,v652),"nl") do
R.call(v360,v652)
end
R.call(v363,v652,"{")
local v667 = R.call(v403,v652)
do return R.list("closure",v663,v667,v664,v665) end
end
R.call(v360,v652)
if R.bin("==",v654,"num") then
do return R.list("num",v655) end
end
if R.bin("==",v654,"str") then
do return R.list("str",v655) end
end
if (R.bin("==",v655,"true") or R.bin("==",v655,"false")) then
do return R.list("bool",v655) end
end
if R.bin("==",v655,"None") then
do return R.list("none") end
end
if R.bin("==",v654,"atom") then
local v668 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v655,R.num("2"),R.call(P["len"],v655))
do return R.list("atom",v668) end
end
if R.bin("==",v654,"name") then
do return R.list("var",v655) end
end
R.call(v354,R.bin("+","unexpected token ",v655))
do return R.list("none") end

end
return R.None
end end
error("no matching clause for parse_primary") end)
v352["parse_primary"] = v404
end
local v669 = {__module=true}
do
local v670
local v671
local v672
local v673
local v674
local v675
local v676
local v677
local v678
v670 = R.fn("module_loaded",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v679 = R.patternArg(A,K,0,"root")
local v680 = R.patternArg(A,K,1,"ctx")

do
for v681 in R.iter(R.get(v680,R.num("3"))) do
if true then
local v682 = v681

if R.bin("==",R.get(v682,R.num("0")),v679) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loaded") end)
v669["module_loaded"] = v670
v671 = R.fn("module_loading",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v683 = R.patternArg(A,K,0,"root")
local v684 = R.patternArg(A,K,1,"ctx")

do
for v685 in R.iter(R.get(v684,R.num("13"))) do
if true then
local v686 = v685

if R.bin("==",v686,v683) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loading") end)
v669["module_loading"] = v671
v672 = R.fn("read_module_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir"},false,false) then
local v687 = R.patternArg(A,K,0,"root")
local v688 = R.patternArg(A,K,1,"dir")

do
local v689 = R.bin("+",R.bin("+",R.bin("+",v688,"/"),v687),".simp")
local v690 = R.call(P["read_file"],v689)
if (not R.call(P["is_err"],v690)) then
do return R.list(R.call(P["unwrap"],v690),v689) end
end
local v691 = R.bin("+",R.bin("+",R.bin("+",v688,"/"),v687),"/mod.simp")
local v692 = R.call(P["read_file"],v691)
if R.call(P["is_err"],v692) then
R.call(v352["fail"],R.bin("+",R.bin("+",R.bin("+","missing module ",v687),": "),R.call(R["str"],R.call(P["unwrap_err"],v692))))
end
do return R.list(R.call(P["unwrap"],v692),v691) end

end
return R.None
end end
error("no matching clause for read_module_source") end)
v669["read_module_source"] = v672
v673 = R.fn("collect_inline_mods",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v693 = R.patternArg(A,K,0,"stmts")
local v694 = R.patternArg(A,K,1,"out")

do
for v695 in R.iter(v693) do
if true then
local v696 = v695

if R.bin("==",R.get(v696,R.num("0")),"mod") then
R.call(P["push_back"],v694,R.get(v696,R.num("1")))
R.call(v673,R.get(v696,R.num("2")),v694)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_inline_mods") end)
v669["collect_inline_mods"] = v673
v674 = R.fn("name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v697 = R.patternArg(A,K,0,"items")
local v698 = R.patternArg(A,K,1,"want")

do
for v699 in R.iter(v697) do
if true then
local v700 = v699

if R.bin("==",v700,v698) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for name_in_list") end)
v669["name_in_list"] = v674
v675 = R.fn("load_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir","ctx"},false,false) then
local v701 = R.patternArg(A,K,0,"root")
local v702 = R.patternArg(A,K,1,"dir")
local v703 = R.patternArg(A,K,2,"ctx")

do
if R.call(v670,v701,v703) then
do return R["None"] end
end
if R.call(v671,v701,v703) then
R.call(v352["fail"],R.bin("+","import cycle at module ",v701))
end
R.call(P["push_back"],R.get(v703,R.num("13")),v701)
local v704 = R.call(v672,v701,v702)
local v705 = R.get(v704,R.num("0"))
R.call(v271["set_lex_file"],R.get(v704,R.num("1")))
R.call(v352["set_source_file"],R.get(v704,R.num("1")))
local v706 = R.call(v271["lex"],v705)
local v707 = R.list(v706,R.num("0"),false,R.list())
local v708 = R.call(v352["parse_program"],v707)
R.call(v678,v708,v702,v703)
R.call(P["remove"],R.get(v703,R.num("13")),R.bin("-",R.call(P["len"],R.get(v703,R.num("13"))),R.num("1")))
R.call(P["push_back"],R.get(v703,R.num("3")),R.list(v701,v708,v705))
do return R["None"] end

end
return R.None
end end
error("no matching clause for load_module") end)
v669["load_module"] = v675
v676 = R.fn("package_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v709 = R.patternArg(A,K,0,"root")
local v710 = R.patternArg(A,K,1,"ctx")

do
if R.bin("<=",R.call(P["len"],v710),R.num("14")) then
do return false end
end
do return R.call(v674,R.get(v710,R.num("14")),v709) end

end
return R.None
end end
error("no matching clause for package_root") end)
v669["package_root"] = v676
v677 = R.fn("resolve_uses_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx","inline_names"},false,false) then
local v711 = R.patternArg(A,K,0,"stmts")
local v712 = R.patternArg(A,K,1,"dir")
local v713 = R.patternArg(A,K,2,"ctx")
local v714 = R.patternArg(A,K,3,"inline_names")

do
for v715 in R.iter(v711) do
if true then
local v716 = v715

if R.bin("==",R.get(v716,R.num("0")),"use") then
local v717 = R.get(v716,R.num("1"))
if R.bin(">",R.call(P["len"],v717),R.num("0")) then
local v718 = R.get(R.get(v717,R.num("0")),R.num("1"))
if ((R.bin("!=",v718,"FunTools") and (not R.call(v674,v714,v718))) and (not R.call(v676,v718,v713))) then
R.call(v675,v718,v712,v713)
end
end
elseif R.bin("==",R.get(v716,R.num("0")),"mod") then
R.call(v677,R.get(v716,R.num("2")),v712,v713,v714)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses_with") end)
v669["resolve_uses_with"] = v677
v678 = R.fn("resolve_uses",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx"},false,false) then
local v719 = R.patternArg(A,K,0,"stmts")
local v720 = R.patternArg(A,K,1,"dir")
local v721 = R.patternArg(A,K,2,"ctx")

do
local v722 = R.list()
R.call(v673,v719,v722)
R.call(v677,v719,v720,v721,v722)
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses") end)
v669["resolve_uses"] = v678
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
local v733
local v734
local v735
local v736
local v737
local v738
local v739
local v740
local v741
local v742
v724 = R.fn("in_type_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v743 = R.patternArg(A,K,0,"items")
local v744 = R.patternArg(A,K,1,"want")

do
for v745 in R.iter(v743) do
if true then
local v746 = v745

if R.bin("==",v746,v744) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_type_list") end)
v723["in_type_list"] = v724
v725 = R.fn("type_starts_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v747 = R.patternArg(A,K,0,"s")

do
do return (R.bin(">",R.call(P["len"],v747),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v747,R.num("1"),R.num("1")),"'")) end

end
return R.None
end end
error("no matching clause for type_starts_quote") end)
v723["type_starts_quote"] = v725
v726 = R.fn("type_text_slice",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","start","stop"},false,false) then
local v748 = R.patternArg(A,K,0,"items")
local v749 = R.patternArg(A,K,1,"start")
local v750 = R.patternArg(A,K,2,"stop")

do
local v751 = R.list()
local v752 = v749
while (R.bin("<",v752,v750) and R.bin("<",v752,R.call(P["len"],v748))) do
R.call(P["push_back"],v751,R.get(v748,v752))
v752 = R.assign(v752,R.bin("+",v752,R.num("1")))
end
do return v751 end

end
return R.None
end end
error("no matching clause for type_text_slice") end)
v723["type_text_slice"] = v726
v727 = R.fn("normalize_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens"},false,false) then
local v753 = R.patternArg(A,K,0,"tokens")

do
local v754 = R.list()
local v755 = R.num("0")
while R.bin("<",v755,R.call(P["len"],v753)) do
local v756 = R.get(v753,v755)
if ((R.bin("==",v756,"'") and R.bin("<",R.bin("+",v755,R.num("1")),R.call(P["len"],v753))) and R.bin("!=",R.get(v753,R.bin("+",v755,R.num("1"))),"(")) then
R.call(P["push_back"],v754,R.bin("+","'",R.get(v753,R.bin("+",v755,R.num("1")))))
v755 = R.assign(v755,R.bin("+",v755,R.num("2")))
else
R.call(P["push_back"],v754,v756)
v755 = R.assign(v755,R.bin("+",v755,R.num("1")))
end
end
do return v754 end

end
return R.None
end end
error("no matching clause for normalize_type_tokens") end)
v723["normalize_type_tokens"] = v727
v728 = R.fn("find_type_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"aliases","name"},false,false) then
local v757 = R.patternArg(A,K,0,"aliases")
local v758 = R.patternArg(A,K,1,"name")

do
for v759 in R.iter(v757) do
if true then
local v760 = v759

if R.bin("==",R.get(v760,R.num("0")),v758) then
do return v760 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for find_type_alias") end)
v723["find_type_alias"] = v728
v729 = R.fn("alias_param_index",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","tok"},false,false) then
local v761 = R.patternArg(A,K,0,"params")
local v762 = R.patternArg(A,K,1,"tok")

do
local v763 = R.num("0")
while R.bin("<",v763,R.call(P["len"],v761)) do
if R.bin("==",R.get(v761,v763),v762) then
do return v763 end
end
v763 = R.assign(v763,R.bin("+",v763,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for alias_param_index") end)
v723["alias_param_index"] = v729
v730 = R.fn("type_quote_arg",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v764 = R.patternArg(A,K,0,"body")

do
if R.bin("==",R.call(P["len"],v764),R.num("0")) then
do return R.list() end
end
local v765 = false
local v766 = R.num("0")
for v767 in R.iter(v764) do
if true then
local v768 = v767

if (R.bin("==",v768,"(") or R.bin("==",v768,"[")) then
v766 = R.assign(v766,R.bin("+",v766,R.num("1")))
elseif (R.bin("==",v768,")") or R.bin("==",v768,"]")) then
v766 = R.assign(v766,R.bin("-",v766,R.num("1")))
elseif (R.bin("==",v768,"|") and R.bin("==",v766,R.num("0"))) then
v765 = R.assign(v765,true)
end
end end
if (v765 or R.bin("==",R.get(v764,R.num("0")),"(")) then
local v769 = R.list("'","(")
for v770 in R.iter(v764) do
if true then
local v771 = v770

R.call(P["push_back"],v769,v771)
end end
R.call(P["push_back"],v769,")")
do return v769 end
end
if R.call(v725,R.get(v764,R.num("0"))) then
do return v764 end
end
local v772 = R.list(R.bin("+","'",R.get(v764,R.num("0"))))
local v773 = R.num("1")
while R.bin("<",v773,R.call(P["len"],v764)) do
R.call(P["push_back"],v772,R.get(v764,v773))
v773 = R.assign(v773,R.bin("+",v773,R.num("1")))
end
do return v772 end

end
return R.None
end end
error("no matching clause for type_quote_arg") end)
v723["type_quote_arg"] = v730
v731 = R.fn("type_group_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","open_at"},false,false) then
local v774 = R.patternArg(A,K,0,"tokens")
local v775 = R.patternArg(A,K,1,"open_at")

do
local v776 = R.num("0")
local v777 = v775
while R.bin("<",v777,R.call(P["len"],v774)) do
if R.bin("==",R.get(v774,v777),"(") then
v776 = R.assign(v776,R.bin("+",v776,R.num("1")))
elseif R.bin("==",R.get(v774,v777),")") then
v776 = R.assign(v776,R.bin("-",v776,R.num("1")))
if R.bin("==",v776,R.num("0")) then
do return v777 end
end
end
v777 = R.assign(v777,R.bin("+",v777,R.num("1")))
end
do return R.bin("-",R.call(P["len"],v774),R.num("1")) end

end
return R.None
end end
error("no matching clause for type_group_end") end)
v723["type_group_end"] = v731
v732 = R.fn("expand_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars","depth"},false,false) then
local v778 = R.patternArg(A,K,0,"tokens")
local v779 = R.patternArg(A,K,1,"aliases")
local v780 = R.patternArg(A,K,2,"vars")
local v781 = R.patternArg(A,K,3,"depth")

do
if (R.bin(">",v781,R.num("32")) or R.bin("==",R.call(P["len"],v779),R.num("0"))) then
do return v778 end
end
local v782 = R.list()
local v783 = R.num("0")
while R.bin("<",v783,R.call(P["len"],v778)) do
local v784 = R.get(v778,v783)
if ((R.bin("==",v784,"'") and R.bin("<",R.bin("+",v783,R.num("1")),R.call(P["len"],v778))) and R.bin("==",R.get(v778,R.bin("+",v783,R.num("1"))),"(")) then
local v785 = R.call(v731,v778,R.bin("+",v783,R.num("1")))
local v786 = R.call(v726,v778,R.bin("+",v783,R.num("2")),v785)
R.call(P["push_back"],v782,"'")
R.call(P["push_back"],v782,"(")
for v787 in R.iter(R.call(v732,v786,v779,v780,R.bin("+",v781,R.num("1")))) do
if true then
local v788 = v787

R.call(P["push_back"],v782,v788)
end end
R.call(P["push_back"],v782,")")
v783 = R.assign(v783,R.bin("+",v785,R.num("1")))
elseif (R.call(v725,v784) and R.bin(">",R.call(P["len"],v784),R.num("1"))) then
local v789 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v784,R.num("2"),R.call(P["len"],v784))
local v790 = R.list()
if (not R.call(v724,v780,v789)) then
v790 = R.assign(v790,R.call(v728,v779,v789))
end
if (R.bin(">",R.call(P["len"],v790),R.num("0")) and R.bin("==",R.call(P["len"],R.get(v790,R.num("1"))),R.num("0"))) then
local v791 = R.call(v732,R.get(v790,R.num("2")),v779,v780,R.bin("+",v781,R.num("1")))
for v792 in R.iter(R.call(v730,v791)) do
if true then
local v793 = v792

R.call(P["push_back"],v782,v793)
end end
v783 = R.assign(v783,R.bin("+",v783,R.num("1")))
else
R.call(P["push_back"],v782,v784)
v783 = R.assign(v783,R.bin("+",v783,R.num("1")))
end
else
local v794 = R.call(v728,v779,v784)
if R.bin("==",R.call(P["len"],v794),R.num("0")) then
R.call(P["push_back"],v782,v784)
v783 = R.assign(v783,R.bin("+",v783,R.num("1")))
elseif R.bin("==",R.call(P["len"],R.get(v794,R.num("1"))),R.num("0")) then
for v795 in R.iter(R.call(v732,R.get(v794,R.num("2")),v779,v780,R.bin("+",v781,R.num("1")))) do
if true then
local v796 = v795

R.call(P["push_back"],v782,v796)
end end
v783 = R.assign(v783,R.bin("+",v783,R.num("1")))
else
local v797 = R.call(P["len"],R.get(v794,R.num("1")))
local v798 = R.list()
local v799 = R.bin("+",v783,R.num("1"))
while (R.bin("<",R.call(P["len"],v798),v797) and R.bin("<",v799,R.call(P["len"],v778))) do
if ((R.bin("==",R.get(v778,v799),"'") and R.bin("<",R.bin("+",v799,R.num("1")),R.call(P["len"],v778))) and R.bin("==",R.get(v778,R.bin("+",v799,R.num("1"))),"(")) then
local v800 = R.call(v731,v778,R.bin("+",v799,R.num("1")))
R.call(P["push_back"],v798,R.call(v726,v778,v799,R.bin("+",v800,R.num("1"))))
v799 = R.assign(v799,R.bin("+",v800,R.num("1")))
else
R.call(P["push_back"],v798,R.list(R.get(v778,v799)))
v799 = R.assign(v799,R.bin("+",v799,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v798),v797) then
local v801 = R.list()
for v802 in R.iter(R.get(v794,R.num("2"))) do
if true then
local v803 = v802

local v804 = R.call(v729,R.get(v794,R.num("1")),v803)
if R.bin(">=",v804,R.num("0")) then
for v805 in R.iter(R.call(v732,R.get(v798,v804),v779,v780,R.bin("+",v781,R.num("1")))) do
if true then
local v806 = v805

R.call(P["push_back"],v801,v806)
end end
else
R.call(P["push_back"],v801,v803)
end
end end
for v807 in R.iter(R.call(v732,v801,v779,v780,R.bin("+",v781,R.num("1")))) do
if true then
local v808 = v807

R.call(P["push_back"],v782,v808)
end end
v783 = R.assign(v783,v799)
else
R.call(P["push_back"],v782,v784)
v783 = R.assign(v783,R.bin("+",v783,R.num("1")))
end
end
end
end
do return v782 end

end
return R.None
end end
error("no matching clause for expand_type_tokens") end)
v723["expand_type_tokens"] = v732
v733 = R.fn("ts_peek",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v809 = R.patternArg(A,K,0,"ts")

do
local v810 = R.get(v809,R.num("0"))
local v811 = R.get(v809,R.num("1"))
if R.bin("<",v811,R.call(P["len"],v810)) then
do return R.get(v810,v811) end
end
do return "" end

end
return R.None
end end
error("no matching clause for ts_peek") end)
v723["ts_peek"] = v733
v734 = R.fn("ts_next",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v812 = R.patternArg(A,K,0,"ts")

do
local v813 = R.call(v733,v812)
R.set(v812,R.num("1"),R.bin("+",R.get(v812,R.num("1")),R.num("1")))
do return v813 end

end
return R.None
end end
error("no matching clause for ts_next") end)
v723["ts_next"] = v734
v735 = R.fn("parse_type_union",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v814 = R.patternArg(A,K,0,"ts")

do
local v815 = R.list(R.call(v736,v814,R.call(v734,v814)))
while R.bin("==",R.call(v733,v814),"|") do
R.call(v734,v814)
R.call(P["push_back"],v815,R.call(v736,v814,R.call(v734,v814)))
end
if R.bin("==",R.call(P["len"],v815),R.num("1")) then
do return R.get(v815,R.num("0")) end
end
do return R.list("type","|",v815,R.list()) end

end
return R.None
end end
error("no matching clause for parse_type_union") end)
v723["parse_type_union"] = v735
v736 = R.fn("parse_type_from",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts","first"},false,false) then
local v816 = R.patternArg(A,K,0,"ts")
local v817 = R.patternArg(A,K,1,"first")

do
local v818 = R.list()
local v819 = R.list()
local v820 = (((R.bin("==",v817,"List") or R.bin("==",v817,"Option")) or R.bin("==",v817,"Iterable")) or R.bin("==",v817,"Iterator"))
while R.call(v725,R.call(v733,v816)) do
local v821 = R.call(v734,v816)
local v822 = R.list()
if (R.bin("==",v821,"'") and R.bin("==",R.call(v733,v816),"(")) then
R.call(v734,v816)
v822 = R.assign(v822,R.call(v735,v816))
if R.bin("==",R.call(v733,v816),")") then
R.call(v734,v816)
end
elseif v820 then
v822 = R.assign(v822,R.call(v736,v816,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v821,R.num("2"),R.call(P["len"],v821))))
else
v822 = R.assign(v822,R.list("type",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v821,R.num("2"),R.call(P["len"],v821)),R.list(),R.list()))
end
R.call(P["push_back"],v818,v822)
if v820 then
break
end
end
if R.bin("==",R.call(v733,v816),"%") then
R.call(v734,v816)
if R.bin("==",R.call(v733,v816),"{") then
R.call(v734,v816)
end
while (R.bin("!=",R.call(v733,v816),"}") and R.bin("!=",R.call(v733,v816),"")) do
R.call(P["push_back"],v819,R.call(v734,v816))
if R.bin("==",R.call(v733,v816),",") then
R.call(v734,v816)
end
end
if R.bin("==",R.call(v733,v816),"}") then
R.call(v734,v816)
end
end
if R.bin("==",R.call(v733,v816),"?") then
R.call(v734,v816)
v817 = R.assign(v817,R.bin("+",v817,"?"))
end
do return R.list("type",v817,v818,v819) end

end
return R.None
end end
error("no matching clause for parse_type_from") end)
v723["parse_type_from"] = v736
v737 = R.fn("hex_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v823 = R.patternArg(A,K,0,"n")

do
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v823,R.num("1")),R.bin("+",v823,R.num("1"))) end

end
return R.None
end end
error("no matching clause for hex_digit") end)
v723["hex_digit"] = v737
v738 = R.fn("encode_map_key",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"k"},false,false) then
local v824 = R.patternArg(A,K,0,"k")

do
if R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v824,R.num("1"),R.num("1")),"\"") then
do return v824 end
end
local v825 = "s"
local v826 = R.num("2")
local v827 = R.bin("-",R.call(P["len"],v824),R.num("1"))
while R.bin("<=",v826,v827) do
local v828 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v824,v826)
if (R.bin("==",v828,R.num("92")) and R.bin("<=",R.bin("+",v826,R.num("1")),v827)) then
v826 = R.assign(v826,R.bin("+",v826,R.num("1")))
v828 = R.assign(v828,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v824,v826))
if R.bin("==",v828,R.num("110")) then
v828 = R.assign(v828,R.num("10"))
elseif R.bin("==",v828,R.num("116")) then
v828 = R.assign(v828,R.num("9"))
elseif R.bin("==",v828,R.num("114")) then
v828 = R.assign(v828,R.num("13"))
end
end
local v829 = R.num("0")
local v830 = v828
while R.bin(">=",v830,R.num("16")) do
v830 = R.assign(v830,R.bin("-",v830,R.num("16")))
v829 = R.assign(v829,R.bin("+",v829,R.num("1")))
end
v825 = R.assign(v825,R.bin("+",R.bin("+",v825,R.call(v737,v829)),R.call(v737,v830)))
v826 = R.assign(v826,R.bin("+",v826,R.num("1")))
end
do return v825 end

end
return R.None
end end
error("no matching clause for encode_map_key") end)
v723["encode_map_key"] = v738
v739 = R.fn("encode_type_node",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","vars","is_arg"},false,false) then
local v831 = R.patternArg(A,K,0,"node")
local v832 = R.patternArg(A,K,1,"vars")
local v833 = R.patternArg(A,K,2,"is_arg")

do
local v834 = R.get(v831,R.num("1"))
if (v833 and R.call(v724,v832,R.bin("+","'",v834))) then
do return R.bin("+","'",v834) end
end
local v835 = R.get(v831,R.num("2"))
local v836 = R.get(v831,R.num("3"))
if R.bin(">",R.call(P["len"],v836),R.num("0")) then
local v837 = R.list()
for v838 in R.iter(v836) do
if true then
local v839 = v838

R.call(P["push_back"],v837,R.call(v738,v839))
end end
do return R.bin("+",R.bin("+",R.bin("+",v834,"%{"),R.call(P["join"],v837,",")),"}") end
end
if R.bin("==",R.call(P["len"],v835),R.num("0")) then
do return v834 end
end
local v840 = R.list()
for v841 in R.iter(v835) do
if true then
local v842 = v841

R.call(P["push_back"],v840,R.call(v739,v842,v832,true))
end end
if R.bin("==",v834,"|") then
do return R.call(P["join"],v840,"|") end
end
do return R.bin("+",R.bin("+",R.bin("+",v834,"["),R.call(P["join"],v840,",")),"]") end

end
return R.None
end end
error("no matching clause for encode_type_node") end)
v723["encode_type_node"] = v739
v740 = R.fn("type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v843 = R.patternArg(A,K,0,"tokens")
local v844 = R.patternArg(A,K,1,"aliases")
local v845 = R.patternArg(A,K,2,"vars")

do
local v846 = R.call(v727,v843)
do return R.call(v732,v846,v844,v845,R.num("0")) end

end
return R.None
end end
error("no matching clause for type_tokens") end)
v723["type_tokens"] = v740
v741 = R.fn("type_encode",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v847 = R.patternArg(A,K,0,"tokens")
local v848 = R.patternArg(A,K,1,"aliases")
local v849 = R.patternArg(A,K,2,"vars")

do
local v850 = R.call(v740,v847,v848,v849)
if R.bin("==",R.call(P["len"],v850),R.num("0")) then
do return "" end
end
local v851 = R.list(v850,R.num("0"))
local v852 = R.call(v735,v851)
do return R.call(v739,v852,v849,false) end

end
return R.None
end end
error("no matching clause for type_encode") end)
v723["type_encode"] = v741
v742 = R.fn("type_display",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v853 = R.patternArg(A,K,0,"tokens")
local v854 = R.patternArg(A,K,1,"aliases")
local v855 = R.patternArg(A,K,2,"vars")

do
local v856 = R.call(v740,v853,v854,v855)
do return R.call(P["join"],v856,"") end

end
return R.None
end end
error("no matching clause for type_display") end)
v723["type_display"] = v742
end
local v857 = {__module=true}
do
local v858
local v859
local v860
local v861
local v862
local v863
local v864
local v865
local v866
local v867
local v868
local v869
local v870
local v871
local v872
local v873
local v874
local v875
local v876
local v877
local v878
local v879
local v880
local v881
local v882
local v883
local v884
local v885
local v886
local v887
local v888
local v889
local v890
local v891
local v892
local v893
local v894
local v895
local v896
local v897
local v898
local v899
local v900
local v901
local v902
local v903
local v904
local v905
local v906
local v907
local v908
local v909
local v910
local v911
local v912
local v913
local v914
v858 = R.fn("builtin_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list("Lua","print","str","Some","Ok","Err","chan","channel","spawn","join","send","recv","receive","close","select","yield","C","cdef","loadlib","cstr","cwd","path_exists","make_dir","remove_tree","list_dir","copy_file","filter","map","transform","size","len","empty","all","any","for_each","sum","reduce","fold","collect","enumerate","range","zip","keys","values","at","front","back","capacity","reserve","shrink_to_fit","insert","push_back","push_front","push","append","emplace_back","remove","pop_back","pop_front","pop","erase","clear","resize","extend","assign","slice","swap","reverse","sort","sorted","find_if","find","contains","count","split","join","lower","upper","trim","trim_start","trim_end","starts_with","ends_with","replace","utf8_len","utf8_chars","utf8_slice","is_some","is_none","is_ok","is_err","ok","err","unwrap","unwrap_err","expect","expect_err","unwrap_or","unwrap_or_else","map_err","and_then","or_else","or","ok_or","ok_or_else","is_some_and","is_ok_and","inspect","map_or","map_or_else","flatten","flat_map","filter_map","partition","group_by","unique","take","skip","take_while","skip_while","min_by","max_by","sort_by","index_of","sum_by","entries","has_key","get_or","merge","map_values","put","update","abs","min","max","clamp","floor","ceil","round","gcd","divmod","parse_int","parse_decimal","sqrt","pow","random","random_int","random_seed","cli_args","env","read_file","write_file","read_stdin","exit","path_join","path_dirname","path_basename","path_ext") end

end
return R.None
end end
error("no matching clause for builtin_list") end)
v857["builtin_list"] = v858
v859 = R.fn("in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v915 = R.patternArg(A,K,0,"items")
local v916 = R.patternArg(A,K,1,"want")

do
for v917 in R.iter(v915) do
if true then
local v918 = v917

if R.bin("==",v918,v916) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_list") end)
v857["in_list"] = v859
v860 = R.fn("is_builtin",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v919 = R.patternArg(A,K,0,"name")

do
do return R.call(v859,R.call(v858),v919) end

end
return R.None
end end
error("no matching clause for is_builtin") end)
v857["is_builtin"] = v860
v861 = R.fn("builtin_ref",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v920 = R.patternArg(A,K,0,"name")

do
if ((((((((((((((((((((((((R.bin("==",v920,"Lua") or R.bin("==",v920,"print")) or R.bin("==",v920,"str")) or R.bin("==",v920,"Some")) or R.bin("==",v920,"Ok")) or R.bin("==",v920,"Err")) or R.bin("==",v920,"chan")) or R.bin("==",v920,"channel")) or R.bin("==",v920,"spawn")) or R.bin("==",v920,"send")) or R.bin("==",v920,"recv")) or R.bin("==",v920,"receive")) or R.bin("==",v920,"close")) or R.bin("==",v920,"select")) or R.bin("==",v920,"yield")) or R.bin("==",v920,"C")) or R.bin("==",v920,"cdef")) or R.bin("==",v920,"loadlib")) or R.bin("==",v920,"cstr")) or R.bin("==",v920,"cwd")) or R.bin("==",v920,"path_exists")) or R.bin("==",v920,"make_dir")) or R.bin("==",v920,"remove_tree")) or R.bin("==",v920,"list_dir")) or R.bin("==",v920,"copy_file")) then
do return R.bin("+",R.bin("+","R[",R.call(v881,v920)),"]") end
end
do return R.bin("+",R.bin("+","P[",R.call(v881,v920)),"]") end

end
return R.None
end end
error("no matching clause for builtin_ref") end)
v857["builtin_ref"] = v861
v862 = R.fn("is_user_fn",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v921 = R.patternArg(A,K,0,"name")
local v922 = R.patternArg(A,K,1,"ctx")

do
do return R.call(v859,R.get(v922,R.num("0")),v921) end

end
return R.None
end end
error("no matching clause for is_user_fn") end)
v857["is_user_fn"] = v862
v863 = R.fn("add_local_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"out","name"},false,false) then
local v923 = R.patternArg(A,K,0,"out")
local v924 = R.patternArg(A,K,1,"name")

do
if (not R.call(v859,v923,v924)) then
R.call(P["push_back"],v923,v924)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_local_name") end)
v857["add_local_name"] = v863
v864 = R.fn("collect_pat_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","out"},false,false) then
local v925 = R.patternArg(A,K,0,"pat")
local v926 = R.patternArg(A,K,1,"out")

do
local v927 = R.get(v925,R.num("0"))
if R.bin("==",v927,"pann") then
R.call(v864,R.get(v925,R.num("1")),v926)
elseif R.bin("==",v927,"pvar") then
R.call(v863,v926,R.get(v925,R.num("1")))
elseif R.bin("==",v927,"plist") then
for v928 in R.iter(R.get(v925,R.num("1"))) do
if true then
local v929 = v928

R.call(v864,v929,v926)
end end
for v930 in R.iter(R.get(v925,R.num("2"))) do
if true then
local v931 = v930

R.call(v864,v931,v926)
end end
elseif R.bin("==",v927,"ptag") then
for v932 in R.iter(R.get(v925,R.num("2"))) do
if true then
local v933 = v932

R.call(v864,v933,v926)
end end
elseif R.bin("==",v927,"ptuple") then
for v934 in R.iter(R.get(v925,R.num("1"))) do
if true then
local v935 = v934

R.call(v864,v935,v926)
end end
elseif R.bin("==",v927,"pmap") then
for v936 in R.iter(R.get(v925,R.num("2"))) do
if true then
local v937 = v936

R.call(v865,v937,v926)
end end
for v938 in R.iter(R.get(v925,R.num("3"))) do
if true then
local v939 = v938

R.call(v864,v939,v926)
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_pat_locals") end)
v857["collect_pat_locals"] = v864
v865 = R.fn("collect_expr_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","out"},false,false) then
local v940 = R.patternArg(A,K,0,"node")
local v941 = R.patternArg(A,K,1,"out")

do
local v942 = R.get(v940,R.num("0"))
if R.bin("==",v942,"closure") then
for v943 in R.iter(R.get(v940,R.num("1"))) do
if true then
local v944 = v943

R.call(v864,v944,v941)
end end
if (R.bin(">",R.call(P["len"],v940),R.num("3")) and R.bin(">",R.call(P["len"],R.get(v940,R.num("3"))),R.num("0"))) then
R.call(v864,R.get(v940,R.num("3")),v941)
end
if (R.bin(">",R.call(P["len"],v940),R.num("4")) and R.bin(">",R.call(P["len"],R.get(v940,R.num("4"))),R.num("0"))) then
R.call(v864,R.get(v940,R.num("4")),v941)
end
R.call(v866,R.get(v940,R.num("2")),v941)
elseif R.bin("==",v942,"decorate") then
for v945 in R.iter(R.get(v940,R.num("1"))) do
if true then
local v946 = v945

R.call(v865,v946,v941)
end end
R.call(v865,R.get(v940,R.num("2")),v941)
elseif R.bin("==",v942,"ifexpr") then
for v947 in R.iter(R.get(v940,R.num("1"))) do
if true then
local v948 = v947

R.call(v865,R.get(v948,R.num("0")),v941)
R.call(v866,R.get(v948,R.num("1")),v941)
end end
R.call(v866,R.get(v940,R.num("2")),v941)
elseif R.bin("==",v942,"matchexpr") then
for v949 in R.iter(R.get(v940,R.num("1"))) do
if true then
local v950 = v949

R.call(v865,v950,v941)
end end
for v951 in R.iter(R.get(v940,R.num("2"))) do
if true then
local v952 = v951

R.call(v864,R.get(v952,R.num("0")),v941)
for v953 in R.iter(R.get(v952,R.num("1"))) do
if true then
local v954 = v953

R.call(v865,v954,v941)
end end
R.call(v866,R.get(v952,R.num("2")),v941)
end end
elseif R.bin("==",v942,"loopexpr") then
R.call(v865,R.get(v940,R.num("2")),v941)
if R.bin(">",R.call(P["len"],R.get(v940,R.num("3"))),R.num("0")) then
R.call(v864,R.get(v940,R.num("3")),v941)
end
if R.bin(">",R.call(P["len"],R.get(v940,R.num("4"))),R.num("0")) then
R.call(v865,R.get(v940,R.num("4")),v941)
end
R.call(v866,R.get(v940,R.num("5")),v941)
elseif R.bin("==",v942,"call") then
R.call(v865,R.get(v940,R.num("1")),v941)
for v955 in R.iter(R.get(v940,R.num("2"))) do
if true then
local v956 = v955

R.call(v865,v956,v941)
end end
elseif R.bin("==",v942,"field") then
R.call(v865,R.get(v940,R.num("1")),v941)
elseif R.bin("==",v942,"index") then
R.call(v865,R.get(v940,R.num("1")),v941)
R.call(v865,R.get(v940,R.num("2")),v941)
elseif (R.bin("==",v942,"list") or R.bin("==",v942,"tuple")) then
for v957 in R.iter(R.get(v940,R.num("1"))) do
if true then
local v958 = v957

R.call(v865,v958,v941)
end end
elseif R.bin("==",v942,"maplit") then
for v959 in R.iter(R.get(v940,R.num("2"))) do
if true then
local v960 = v959

R.call(v865,v960,v941)
end end
for v961 in R.iter(R.get(v940,R.num("3"))) do
if true then
local v962 = v961

R.call(v865,v962,v941)
end end
elseif R.bin("==",v942,"unary") then
R.call(v865,R.get(v940,R.num("2")),v941)
elseif R.bin("==",v942,"binary") then
R.call(v865,R.get(v940,R.num("2")),v941)
R.call(v865,R.get(v940,R.num("3")),v941)
elseif R.bin("==",v942,"propagate") then
R.call(v865,R.get(v940,R.num("1")),v941)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_expr_locals") end)
v857["collect_expr_locals"] = v865
v866 = R.fn("collect_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v963 = R.patternArg(A,K,0,"stmts")
local v964 = R.patternArg(A,K,1,"out")

do
for v965 in R.iter(v963) do
if true then
local v966 = v965

local v967 = R.get(v966,R.num("0"))
if R.bin("==",v967,"decl") then
R.call(v863,v964,R.get(v966,R.num("1")))
R.call(v865,R.get(v966,R.num("2")),v964)
elseif R.bin("==",v967,"decl_typed") then
R.call(v863,v964,R.get(v966,R.num("1")))
R.call(v865,R.get(v966,R.num("3")),v964)
elseif R.bin("==",v967,"destructure") then
R.call(v864,R.get(v966,R.num("1")),v964)
R.call(v865,R.get(v966,R.num("2")),v964)
elseif R.bin("==",v967,"labeled") then
R.call(v866,R.get(v966,R.num("2")),v964)
elseif R.bin("==",v967,"assign") then
if R.bin("==",R.get(R.get(v966,R.num("1")),R.num("0")),"var") then
R.call(v863,v964,R.get(R.get(v966,R.num("1")),R.num("1")))
end
R.call(v865,R.get(v966,R.num("2")),v964)
elseif R.bin("==",v967,"expr") then
R.call(v865,R.get(v966,R.num("1")),v964)
elseif R.bin("==",v967,"return") then
R.call(v865,R.get(v966,R.num("1")),v964)
elseif R.bin("==",v967,"break_value") then
R.call(v865,R.get(v966,R.num("1")),v964)
elseif R.bin("==",v967,"send") then
R.call(v865,R.get(v966,R.num("1")),v964)
R.call(v865,R.get(v966,R.num("2")),v964)
elseif R.bin("==",v967,"go") then
R.call(v865,R.get(v966,R.num("1")),v964)
elseif R.bin("==",v967,"yield") then
R.call(v865,R.get(v966,R.num("1")),v964)
elseif R.bin("==",v967,"select") then
for v968 in R.iter(R.get(v966,R.num("1"))) do
if true then
local v969 = v968

if R.bin("==",R.get(v969,R.num("0")),"recv") then
if R.bin("!=",R.get(v969,R.num("1")),"") then
R.call(v863,v964,R.get(v969,R.num("1")))
end
R.call(v865,R.get(v969,R.num("2")),v964)
R.call(v866,R.get(v969,R.num("3")),v964)
elseif R.bin("==",R.get(v969,R.num("0")),"send") then
R.call(v865,R.get(v969,R.num("1")),v964)
R.call(v865,R.get(v969,R.num("2")),v964)
R.call(v866,R.get(v969,R.num("3")),v964)
else
R.call(v866,R.get(v969,R.num("1")),v964)
end
end end
elseif R.bin("==",v967,"if") then
for v970 in R.iter(R.get(v966,R.num("1"))) do
if true then
local v971 = v970

R.call(v865,R.get(v971,R.num("0")),v964)
R.call(v866,R.get(v971,R.num("1")),v964)
end end
R.call(v866,R.get(v966,R.num("2")),v964)
elseif R.bin("==",v967,"while") then
R.call(v865,R.get(v966,R.num("1")),v964)
R.call(v866,R.get(v966,R.num("2")),v964)
elseif R.bin("==",v967,"for") then
R.call(v864,R.get(v966,R.num("1")),v964)
R.call(v865,R.get(v966,R.num("2")),v964)
R.call(v866,R.get(v966,R.num("3")),v964)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_stmt_locals") end)
v857["collect_stmt_locals"] = v866
v867 = R.fn("copy_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v972 = R.patternArg(A,K,0,"items")

do
local v973 = R.list()
for v974 in R.iter(v972) do
if true then
local v975 = v974

R.call(P["push_back"],v973,v975)
end end
do return v973 end

end
return R.None
end end
error("no matching clause for copy_list") end)
v857["copy_list"] = v867
v868 = R.fn("ctx_extra",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","idx"},false,false) then
local v976 = R.patternArg(A,K,0,"ctx")
local v977 = R.patternArg(A,K,1,"idx")

do
if R.bin(">",R.call(P["len"],v976),v977) then
do return R.get(v976,v977) end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ctx_extra") end)
v857["ctx_extra"] = v868
v869 = R.fn("var_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v978 = R.patternArg(A,K,0,"name")

do
if (R.bin(">",R.call(P["len"],v978),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v978,R.num("1"),R.num("1")),"$")) then
do return R.bin("+","priv_",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v978,R.num("2"),R.call(P["len"],v978))) end
end
do return v978 end

end
return R.None
end end
error("no matching clause for var_name") end)
v857["var_name"] = v869
v870 = R.fn("is_private_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v979 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">",R.call(P["len"],v979),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v979,R.num("1"),R.num("1")),"$")) end

end
return R.None
end end
error("no matching clause for is_private_name") end)
v857["is_private_name"] = v870
v871 = R.fn("lookup_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v980 = R.patternArg(A,K,0,"ctx")
local v981 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v980),R.num("10")) then
do return "" end
end
local v982 = R.get(v980,R.num("10"))
local v983 = R.bin("-",R.call(P["len"],v982),R.num("1"))
while R.bin(">=",v983,R.num("0")) do
if R.bin("==",R.get(R.get(v982,v983),R.num("0")),v981) then
do return R.get(R.get(v982,v983),R.num("1")) end
end
v983 = R.assign(v983,R.bin("-",v983,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for lookup_binding") end)
v857["lookup_binding"] = v871
v872 = R.fn("add_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v984 = R.patternArg(A,K,0,"ctx")
local v985 = R.patternArg(A,K,1,"name")
local v986 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v984,R.num("10")),R.list(v985,v986))
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_binding") end)
v857["add_binding"] = v872
v873 = R.fn("prealloc_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v987 = R.patternArg(A,K,0,"ctx")
local v988 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v987),R.num("12")) then
do return "" end
end
for v989 in R.iter(R.get(v987,R.num("12"))) do
if true then
local v990 = v989

if R.bin("==",R.get(v990,R.num("0")),v988) then
do return R.get(v990,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for prealloc_get") end)
v857["prealloc_get"] = v873
v874 = R.fn("prealloc_add",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v991 = R.patternArg(A,K,0,"ctx")
local v992 = R.patternArg(A,K,1,"name")
local v993 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v991,R.num("12")),R.list(v992,v993))
do return R["None"] end

end
return R.None
end end
error("no matching clause for prealloc_add") end)
v857["prealloc_add"] = v874
v875 = R.fn("fresh_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v994 = R.patternArg(A,K,0,"ctx")
local v995 = R.patternArg(A,K,1,"prefix")

do
local v996 = R.get(v994,R.num("11"))
local v997 = R.get(v996,R.num("0"))
R.set(v996,R.num("0"),R.bin("+",v997,R.num("1")))
do return R.bin("+",R.bin("+","_",v995),R.call(R["str"],v997)) end

end
return R.None
end end
error("no matching clause for fresh_name") end)
v857["fresh_name"] = v875
v876 = R.fn("child_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","extra"},false,false) then
local v998 = R.patternArg(A,K,0,"ctx")
local v999 = R.patternArg(A,K,1,"extra")

do
local v1000 = R.call(v867,R.call(v868,v998,R.num("5")))
for v1001 in R.iter(v999) do
if true then
local v1002 = v1001

R.call(v863,v1000,v1002)
end end
local v1003 = R.call(v867,R.call(v868,v998,R.num("6")))
do return R.list(R.get(v998,R.num("0")),R.get(v998,R.num("1")),R.get(v998,R.num("2")),R.get(v998,R.num("3")),R.get(v998,R.num("4")),v1000,v1003,R.call(v867,R.call(v868,v998,R.num("7"))),R.call(v867,R.call(v868,v998,R.num("8"))),R.call(v867,R.call(v868,v998,R.num("9"))),R.call(v867,R.call(v868,v998,R.num("10"))),R.call(v868,v998,R.num("11")),R.call(v867,R.call(v868,v998,R.num("12")))) end

end
return R.None
end end
error("no matching clause for child_ctx") end)
v857["child_ctx"] = v876
v877 = R.fn("child_label_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v1004 = R.patternArg(A,K,0,"ctx")
local v1005 = R.patternArg(A,K,1,"label")

do
local v1006 = R.call(v867,R.call(v868,v1004,R.num("6")))
R.call(P["push_back"],v1006,v1005)
local v1007 = R.call(v867,R.call(v868,v1004,R.num("5")))
do return R.list(R.get(v1004,R.num("0")),R.get(v1004,R.num("1")),R.get(v1004,R.num("2")),R.get(v1004,R.num("3")),R.get(v1004,R.num("4")),v1007,v1006,R.call(v867,R.call(v868,v1004,R.num("7"))),R.call(v867,R.call(v868,v1004,R.num("8"))),R.call(v867,R.call(v868,v1004,R.num("9"))),R.call(v867,R.call(v868,v1004,R.num("10"))),R.call(v868,v1004,R.num("11")),R.call(v867,R.call(v868,v1004,R.num("12")))) end

end
return R.None
end end
error("no matching clause for child_label_ctx") end)
v857["child_label_ctx"] = v877
v878 = R.fn("label_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v1008 = R.patternArg(A,K,0,"ctx")
local v1009 = R.patternArg(A,K,1,"label")

do
if R.bin("<=",R.call(P["len"],v1008),R.num("6")) then
do return false end
end
for v1010 in R.iter(R.get(v1008,R.num("6"))) do
if true then
local v1011 = v1010

if R.bin("==",v1011,v1009) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_present") end)
v857["label_present"] = v878
v879 = R.fn("alias_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v1012 = R.patternArg(A,K,0,"name")
local v1013 = R.patternArg(A,K,1,"ctx")

do
for v1014 in R.iter(R.get(v1013,R.num("4"))) do
if true then
local v1015 = v1014

if R.bin("==",R.get(v1015,R.num("0")),v1012) then
do return R.get(v1015,R.num("1")) end
end
end end
for v1016 in R.iter(R.get(v1013,R.num("1"))) do
if true then
local v1017 = v1016

if R.bin("==",R.get(v1017,R.num("0")),v1012) then
do return R.get(v1017,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for alias_target") end)
v857["alias_target"] = v879
v880 = R.fn("module_field_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","field","ctx"},false,false) then
local v1018 = R.patternArg(A,K,0,"root")
local v1019 = R.patternArg(A,K,1,"field")
local v1020 = R.patternArg(A,K,2,"ctx")

do
for v1021 in R.iter(R.get(v1020,R.num("2"))) do
if true then
local v1022 = v1021

if R.bin("==",R.get(v1022,R.num("0")),v1018) then
if R.call(v859,R.get(v1022,R.num("1")),v1019) then
do return R.bin("+",R.bin("+",R.bin("+","simp_",v1018),"__"),v1019) end
end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for module_field_target") end)
v857["module_field_target"] = v880
v881 = R.fn("lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1023 = R.patternArg(A,K,0,"s")

do
local v1024 = R.list()
R.call(P["push_back"],v1024,"\"")
local v1025 = R.num("1")
local v1026 = R.call(P["len"],v1023)
while R.bin("<=",v1025,v1026) do
local v1027 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1023,v1025)
if R.bin("==",v1027,R.num("34")) then
R.call(P["push_back"],v1024,"\\\"")
elseif R.bin("==",v1027,R.num("92")) then
R.call(P["push_back"],v1024,"\\\\")
elseif R.bin("==",v1027,R.num("10")) then
R.call(P["push_back"],v1024,"\\n")
elseif R.bin("==",v1027,R.num("13")) then
R.call(P["push_back"],v1024,"\\r")
elseif R.bin("==",v1027,R.num("9")) then
R.call(P["push_back"],v1024,"\\t")
else
R.call(P["push_back"],v1024,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1023,v1025,v1025))
end
v1025 = R.assign(v1025,R.bin("+",v1025,R.num("1")))
end
R.call(P["push_back"],v1024,"\"")
do return R.call(P["join"],v1024,"") end

end
return R.None
end end
error("no matching clause for lua_quote") end)
v857["lua_quote"] = v881
v882 = R.fn("trim_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1028 = R.patternArg(A,K,0,"s")

do
local v1029 = R.num("1")
local v1030 = R.call(P["len"],v1028)
while (R.bin("<=",v1029,v1030) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1028,v1029),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1028,v1029),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1028,v1029),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1028,v1029),R.num("13")))) do
v1029 = R.assign(v1029,R.bin("+",v1029,R.num("1")))
end
while (R.bin(">=",v1030,v1029) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1028,v1030),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1028,v1030),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1028,v1030),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1028,v1030),R.num("13")))) do
v1030 = R.assign(v1030,R.bin("-",v1030,R.num("1")))
end
if R.bin("<",v1030,v1029) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1028,v1029,v1030) end

end
return R.None
end end
error("no matching clause for trim_text") end)
v857["trim_text"] = v882
v883 = R.fn("interpolation_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","open_at","last"},false,false) then
local v1031 = R.patternArg(A,K,0,"raw")
local v1032 = R.patternArg(A,K,1,"open_at")
local v1033 = R.patternArg(A,K,2,"last")

do
local v1034 = R.num("1")
local v1035 = R.bin("+",v1032,R.num("1"))
local v1036 = R.num("0")
while R.bin("<=",v1035,v1033) do
local v1037 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1031,v1035)
if R.bin("!=",v1036,R.num("0")) then
if R.bin("==",v1037,R.num("92")) then
v1035 = R.assign(v1035,R.bin("+",v1035,R.num("2")))
elseif R.bin("==",v1037,v1036) then
v1036 = R.assign(v1036,R.num("0"))
v1035 = R.assign(v1035,R.bin("+",v1035,R.num("1")))
else
v1035 = R.assign(v1035,R.bin("+",v1035,R.num("1")))
end
elseif (R.bin("==",v1037,R.num("34")) or R.bin("==",v1037,R.num("96"))) then
v1036 = R.assign(v1036,v1037)
v1035 = R.assign(v1035,R.bin("+",v1035,R.num("1")))
elseif R.bin("==",v1037,R.num("123")) then
v1034 = R.assign(v1034,R.bin("+",v1034,R.num("1")))
v1035 = R.assign(v1035,R.bin("+",v1035,R.num("1")))
elseif R.bin("==",v1037,R.num("125")) then
v1034 = R.assign(v1034,R.bin("-",v1034,R.num("1")))
if R.bin("==",v1034,R.num("0")) then
do return v1035 end
end
v1035 = R.assign(v1035,R.bin("+",v1035,R.num("1")))
else
v1035 = R.assign(v1035,R.bin("+",v1035,R.num("1")))
end
end
R.call(v352["fail"],"unterminated string interpolation")
do return v1033 end

end
return R.None
end end
error("no matching clause for interpolation_end") end)
v857["interpolation_end"] = v883
v884 = R.fn("normalize_triple_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v1038 = R.patternArg(A,K,0,"body")

do
local v1039 = false
local v1040 = R.num("1")
local v1041 = R.call(P["len"],v1038)
while R.bin("<=",v1040,v1041) do
local v1042 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1038,v1040)
if (R.bin("==",v1042,R.num("10")) or R.bin("==",v1042,R.num("13"))) then
v1039 = R.assign(v1039,true)
end
v1040 = R.assign(v1040,R.bin("+",v1040,R.num("1")))
end
local v1043 = R.list()
local v1044 = R.num("1")
local v1045 = R.num("1")
while true do
local v1046 = v1044
while (R.bin("<=",v1046,v1041) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1038,v1046),R.num("10"))) do
v1046 = R.assign(v1046,R.bin("+",v1046,R.num("1")))
end
local v1047 = R.bin("-",v1046,R.num("1"))
if (R.bin(">=",v1047,v1044) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1038,v1047),R.num("13"))) then
v1047 = R.assign(v1047,R.bin("-",v1047,R.num("1")))
end
local v1048 = v1044
if v1039 then
local v1049 = v1044
while (R.bin("<=",v1049,v1047) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1038,v1049),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1038,v1049),R.num("9")))) do
v1049 = R.assign(v1049,R.bin("+",v1049,R.num("1")))
end
if (R.bin("<=",v1049,v1047) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1038,v1049),R.num("124"))) then
v1048 = R.assign(v1048,R.bin("+",v1049,R.num("1")))
end
end
R.call(P["push_back"],v1043,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1038,v1048,v1047))
if R.bin(">",v1046,v1041) then
break
end
R.call(P["push_back"],v1043,"\n")
v1044 = R.assign(v1044,R.bin("+",v1046,R.num("1")))
end
do return R.call(P["join"],v1043,"") end

end
return R.None
end end
error("no matching clause for normalize_triple_content") end)
v857["normalize_triple_content"] = v884
v885 = R.fn("cg_string_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"content","ctx"},false,false) then
local v1050 = R.patternArg(A,K,0,"content")
local v1051 = R.patternArg(A,K,1,"ctx")

do
local v1052 = R.call(P["len"],v1050)
local v1053 = R.list()
local v1054 = R.list()
local v1055 = R.num("1")
while R.bin("<=",v1055,v1052) do
local v1056 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1050,v1055)
if R.bin("==",v1056,R.num("92")) then
if R.bin(">",R.bin("+",v1055,R.num("1")),v1052) then
R.call(v352["fail"],"unterminated string escape")
end
local v1057 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1050,R.bin("+",v1055,R.num("1")))
if R.bin("==",v1057,R.num("110")) then
R.call(P["push_back"],v1054,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("10")))
elseif R.bin("==",v1057,R.num("116")) then
R.call(P["push_back"],v1054,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("9")))
elseif R.bin("==",v1057,R.num("114")) then
R.call(P["push_back"],v1054,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("13")))
elseif ((((((R.bin("==",v1057,R.num("92")) or R.bin("==",v1057,R.num("34"))) or R.bin("==",v1057,R.num("39"))) or R.bin("==",v1057,R.num("123"))) or R.bin("==",v1057,R.num("125"))) or R.bin("==",v1057,R.num("36"))) or R.bin("==",v1057,R.num("35"))) then
R.call(P["push_back"],v1054,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v1057))
else
R.call(v352["fail"],R.bin("+","invalid string escape near ",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1050,v1055,R.bin("+",v1055,R.num("1")))))
end
v1055 = R.assign(v1055,R.bin("+",v1055,R.num("2")))
elseif (R.bin("==",v1056,R.num("123")) or (((R.bin("==",v1056,R.num("36")) or R.bin("==",v1056,R.num("35"))) and R.bin("<=",R.bin("+",v1055,R.num("1")),v1052)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1050,R.bin("+",v1055,R.num("1"))),R.num("123")))) then
local v1058 = v1055
if (R.bin("==",v1056,R.num("36")) or R.bin("==",v1056,R.num("35"))) then
v1058 = R.assign(v1058,R.bin("+",v1055,R.num("1")))
end
if R.bin(">",R.call(P["len"],v1054),R.num("0")) then
R.call(P["push_back"],v1053,R.call(v881,R.call(P["join"],v1054,"")))
v1054 = R.assign(v1054,R.list())
end
local v1059 = R.call(v883,v1050,v1058,v1052)
local v1060 = R.call(v882,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1050,R.bin("+",v1058,R.num("1")),R.bin("-",v1059,R.num("1"))))
if R.bin("==",v1060,"") then
R.call(v352["fail"],"empty string interpolation")
end
local v1061 = R.call(v271["lex"],v1060)
local v1062 = R.list(v1061,R.num("0"),false,R.list())
local v1063 = R.call(v352["parse_expr"],v1062)
R.call(P["push_back"],v1053,R.bin("+",R.bin("+","R.str(",R.call(v891,v1063,v1051)),")"))
v1055 = R.assign(v1055,R.bin("+",v1059,R.num("1")))
else
R.call(P["push_back"],v1054,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1050,v1055,v1055))
v1055 = R.assign(v1055,R.bin("+",v1055,R.num("1")))
end
end
if R.bin(">",R.call(P["len"],v1054),R.num("0")) then
R.call(P["push_back"],v1053,R.call(v881,R.call(P["join"],v1054,"")))
end
if R.bin("==",R.call(P["len"],v1053),R.num("0")) then
do return "\"\"" end
end
if R.bin("==",R.call(P["len"],v1053),R.num("1")) then
do return R.get(v1053,R.num("0")) end
end
do return R.bin("+",R.bin("+","(",R.call(P["join"],v1053," .. ")),")") end

end
return R.None
end end
error("no matching clause for cg_string_content") end)
v857["cg_string_content"] = v885
v886 = R.fn("cg_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","ctx"},false,false) then
local v1064 = R.patternArg(A,K,0,"raw")
local v1065 = R.patternArg(A,K,1,"ctx")

do
if (R.bin(">=",R.call(P["len"],v1064),R.num("6")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1064,R.num("1"),R.num("3")),"\"\"\"")) then
local v1066 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1064,R.num("4"),R.bin("-",R.call(P["len"],v1064),R.num("3")))
do return R.call(v885,R.call(v884,v1066),v1065) end
end
do return R.call(v885,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1064,R.num("2"),R.bin("-",R.call(P["len"],v1064),R.num("1"))),v1065) end

end
return R.None
end end
error("no matching clause for cg_string") end)
v857["cg_string"] = v886
v887 = R.fn("spaces",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"level"},false,false) then
local v1067 = R.patternArg(A,K,0,"level")

do
local v1068 = R.list()
local v1069 = R.num("0")
while R.bin("<",v1069,v1067) do
R.call(P["push_back"],v1068,"    ")
v1069 = R.assign(v1069,R.bin("+",v1069,R.num("1")))
end
do return R.call(P["join"],v1068,"") end

end
return R.None
end end
error("no matching clause for spaces") end)
v857["spaces"] = v887
v888 = R.fn("cg_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","body","level","ctx"},false,false) then
local v1070 = R.patternArg(A,K,0,"lines")
local v1071 = R.patternArg(A,K,1,"body")
local v1072 = R.patternArg(A,K,2,"level")
local v1073 = R.patternArg(A,K,3,"ctx")

do
local v1074 = R.num("0")
while R.bin("<",v1074,R.call(P["len"],v1071)) do
local v1075 = R.get(v1071,v1074)
if (R.bin("==",v1074,R.bin("-",R.call(P["len"],v1071),R.num("1"))) and R.bin("==",R.get(v1075,R.num("0")),"expr")) then
R.call(P["push_back"],v1070,R.bin("+",R.bin("+",R.bin("+",R.call(v887,v1072),"do return "),R.call(v891,R.get(v1075,R.num("1")),v1073))," end"))
else
R.call(v896,v1070,v1075,v1072,v1073)
end
v1074 = R.assign(v1074,R.bin("+",v1074,R.num("1")))
end
R.call(P["push_back"],v1070,R.bin("+",R.call(v887,v1072),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_closure_body") end)
v857["cg_closure_body"] = v888
v889 = R.fn("cg_closure",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1076 = R.patternArg(A,K,0,"node")
local v1077 = R.patternArg(A,K,1,"ctx")

do
local v1078 = R.get(v1076,R.num("1"))
local v1079 = R.get(v1076,R.num("2"))
local v1080 = R.list()
local v1081 = R.list()
if R.bin(">",R.call(P["len"],v1076),R.num("3")) then
v1080 = R.assign(v1080,R.get(v1076,R.num("3")))
end
if R.bin(">",R.call(P["len"],v1076),R.num("4")) then
v1081 = R.assign(v1081,R.get(v1076,R.num("4")))
end
local v1082 = R.list()
for v1083 in R.iter(v1078) do
if true then
local v1084 = v1083

R.call(v864,v1084,v1082)
end end
if R.bin(">",R.call(P["len"],v1080),R.num("0")) then
R.call(v864,v1080,v1082)
end
if R.bin(">",R.call(P["len"],v1081),R.num("0")) then
R.call(v864,v1081,v1082)
end
R.call(v866,v1079,v1082)
local v1085 = R.call(v876,v1077,v1082)
R.set(v1085,R.num("7"),R.list())
R.set(v1085,R.num("8"),R.list())
local v1086 = R.list()
for v1087 in R.iter(v1078) do
if true then
local v1088 = v1087

R.call(P["push_back"],v1086,R.call(v903,v1088))
end end
local v1089 = R.bin("+",R.bin("+","{",R.call(P["join"],v1086,", ")),"}")
local v1090 = R.list()
local v1091 = R.list()
local v1092 = R.list()
local v1093 = R.num("0")
while R.bin("<",v1093,R.call(P["len"],v1078)) do
local v1094 = R.call(v903,R.get(v1078,v1093))
local v1095 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1093)),", "),v1094),")")
local v1096 = R.call(v904,R.get(v1078,v1093),v1095,v1092,v1085)
if R.bin("!=",R.get(v1096,R.num("0")),"true") then
R.call(P["push_back"],v1090,R.get(v1096,R.num("0")))
end
for v1097 in R.iter(R.get(v1096,R.num("1"))) do
if true then
local v1098 = v1097

R.call(P["push_back"],v1091,v1098)
end end
v1093 = R.assign(v1093,R.bin("+",v1093,R.num("1")))
end
local v1099 = "false"
if R.bin(">",R.call(P["len"],v1080),R.num("0")) then
v1099 = R.assign(v1099,"true")
end
local v1100 = "false"
if R.bin(">",R.call(P["len"],v1081),R.num("0")) then
v1100 = R.assign(v1100,"true")
end
if R.bin(">",R.call(P["len"],v1080),R.num("0")) then
local v1101 = R.call(v904,v1080,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1078))),")"),v1092,v1085)
if R.bin("!=",R.get(v1101,R.num("0")),"true") then
R.call(P["push_back"],v1090,R.get(v1101,R.num("0")))
end
for v1102 in R.iter(R.get(v1101,R.num("1"))) do
if true then
local v1103 = v1102

R.call(P["push_back"],v1091,v1103)
end end
end
if R.bin(">",R.call(P["len"],v1081),R.num("0")) then
local v1104 = R.call(v904,v1081,R.bin("+",R.bin("+","R.patternKeys(K,",v1089),")"),v1092,v1085)
if R.bin("!=",R.get(v1104,R.num("0")),"true") then
R.call(P["push_back"],v1090,R.get(v1104,R.num("0")))
end
for v1105 in R.iter(R.get(v1104,R.num("1"))) do
if true then
local v1106 = v1105

R.call(P["push_back"],v1091,v1106)
end end
end
local v1107 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1089),","),v1099),","),v1100),")")
if R.bin(">",R.call(P["len"],v1090),R.num("0")) then
v1107 = R.assign(v1107,R.bin("+",R.bin("+",v1107," and "),R.call(P["join"],v1090," and ")))
end
local v1108 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v881,"<closure>")),",function(...) local A,K=R.args(...)"))
R.call(P["push_back"],v1108,"    local G={}")
R.call(P["push_back"],v1108,R.bin("+",R.bin("+","    if ",v1107)," then"))
for v1109 in R.iter(v1091) do
if true then
local v1110 = v1109

R.call(P["push_back"],v1108,R.bin("+","        ",v1110))
end end
R.call(v888,v1108,v1079,R.num("3"),v1085)
R.call(P["push_back"],v1108,"    end")
R.call(P["push_back"],v1108,R.bin("+",R.bin("+","    error(",R.call(v881,"no matching clause for <closure>")),")"))
R.call(P["push_back"],v1108,"end)")
do return R.call(P["join"],v1108,"\n") end

end
return R.None
end end
error("no matching clause for cg_closure") end)
v857["cg_closure"] = v889
v890 = R.fn("cg_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args","ctx"},false,false) then
local v1111 = R.patternArg(A,K,0,"args")
local v1112 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1111),R.num("0")) then
do return "" end
end
local v1113 = R.list()
for v1114 in R.iter(v1111) do
if true then
local v1115 = v1114

local v1116 = R.get(v1115,R.num("0"))
if R.bin("==",v1116,"spread") then
R.call(P["push_back"],v1113,R.bin("+",R.bin("+","R.spread(",R.call(v891,R.get(v1115,R.num("1")),v1112)),")"))
elseif R.bin("==",v1116,"kwspread") then
R.call(P["push_back"],v1113,R.bin("+",R.bin("+","R.kw(",R.call(v891,R.get(v1115,R.num("1")),v1112)),")"))
elseif R.bin("==",v1116,"named") then
R.call(P["push_back"],v1113,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.named(",R.call(v881,R.get(v1115,R.num("1")))),", "),R.call(v891,R.get(v1115,R.num("2")),v1112)),")"))
else
R.call(P["push_back"],v1113,R.call(v891,v1115,v1112))
end
end end
do return R.bin("+",", ",R.call(P["join"],v1113,", ")) end

end
return R.None
end end
error("no matching clause for cg_args") end)
v857["cg_args"] = v890
v891 = R.fn("cg_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1117 = R.patternArg(A,K,0,"node")
local v1118 = R.patternArg(A,K,1,"ctx")

do
local v1119 = R.get(v1117,R.num("0"))
if R.bin("==",v1119,"num") then
do return R.bin("+",R.bin("+","R.num(",R.call(v881,R.get(v1117,R.num("1")))),")") end
end
if R.bin("==",v1119,"str") then
local v1120 = R.get(v1117,R.num("1"))
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1120,R.num("1"),R.num("1")),"`") then
local v1121 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1120,R.num("2"),R.bin("-",R.call(P["len"],v1120),R.num("1")))
do return R.call(v881,v1121) end
end
do return R.call(v886,v1120,v1118) end
end
if R.bin("==",v1119,"bool") then
do return R.get(v1117,R.num("1")) end
end
if R.bin("==",v1119,"none") then
do return "R.None" end
end
if R.bin("==",v1119,"atom") then
do return R.bin("+",R.bin("+","R.atom(",R.call(v881,R.get(v1117,R.num("1")))),")") end
end
if R.bin("==",v1119,"var") then
local v1122 = R.get(v1117,R.num("1"))
if (R.bin(">",R.call(P["len"],v1118),R.num("5")) and R.call(v859,R.get(v1118,R.num("5")),v1122)) then
do return R.bin("+","v_",R.call(v869,v1122)) end
end
local v1123 = R.call(v871,v1118,v1122)
if R.bin("!=",v1123,"") then
do return v1123 end
end
local v1124 = R.call(v879,v1122,v1118)
if R.bin("!=",v1124,"") then
do return v1124 end
end
if R.call(v862,v1122,v1118) then
do return R.bin("+","simp_",v1122) end
end
if R.call(v860,v1122) then
do return R.call(v861,v1122) end
end
do return R.bin("+","v_",R.call(v869,v1122)) end
end
if R.bin("==",v1119,"list") then
local v1125 = R.get(v1117,R.num("1"))
local v1126 = R.list()
for v1127 in R.iter(v1125) do
if true then
local v1128 = v1127

R.call(P["push_back"],v1126,R.call(v891,v1128,v1118))
end end
do return R.bin("+",R.bin("+","R.list(",R.call(P["join"],v1126,", ")),")") end
end
if R.bin("==",v1119,"tuple") then
local v1129 = R.get(v1117,R.num("1"))
local v1130 = R.list()
for v1131 in R.iter(v1129) do
if true then
local v1132 = v1131

R.call(P["push_back"],v1130,R.call(v891,v1132,v1118))
end end
do return R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1130,", ")),")") end
end
if R.bin("==",v1119,"propagate") then
do return R.bin("+",R.bin("+","R.propagate(",R.call(v891,R.get(v1117,R.num("1")),v1118)),")") end
end
if R.bin("==",v1119,"receive") then
do return R.bin("+",R.bin("+","(function(v) if v==nil then return R.None end return v end)(R.recv(",R.call(v891,R.get(v1117,R.num("1")),v1118)),"))") end
end
if R.bin("==",v1119,"decorate") then
local v1133 = R.call(v891,R.get(v1117,R.num("2")),v1118)
local v1134 = R.get(v1117,R.num("1"))
local v1135 = R.bin("-",R.call(P["len"],v1134),R.num("1"))
while R.bin(">=",v1135,R.num("0")) do
v1133 = R.assign(v1133,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v891,R.get(v1134,v1135),v1118)),", "),v1133),")"))
v1135 = R.assign(v1135,R.bin("-",v1135,R.num("1")))
end
do return v1133 end
end
if R.bin("==",v1119,"field") then
local v1136 = R.get(v1117,R.num("1"))
if (R.bin("==",R.get(v1136,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1118),R.num("5")) and R.call(v859,R.get(v1118,R.num("5")),R.get(v1136,R.num("1")))))) then
local v1137 = R.call(v880,R.get(v1136,R.num("1")),R.get(v1117,R.num("2")),v1118)
if R.bin("!=",v1137,"") then
do return v1137 end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",R.call(v891,R.get(v1117,R.num("1")),v1118)),", "),R.call(v881,R.get(v1117,R.num("2")))),")") end
end
if R.bin("==",v1119,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v891,R.get(v1117,R.num("1")),v1118)),", "),R.call(v891,R.get(v1117,R.num("2")),v1118)),")") end
end
if R.bin("==",v1119,"call") then
local v1138 = R.get(v1117,R.num("1"))
if R.bin("==",R.get(v1138,R.num("0")),"field") then
local v1139 = R.get(v1138,R.num("1"))
local v1140 = R.get(v1138,R.num("2"))
if (R.bin("==",R.get(v1139,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1118),R.num("5")) and R.call(v859,R.get(v1118,R.num("5")),R.get(v1139,R.num("1")))))) then
local v1141 = R.call(v880,R.get(v1139,R.num("1")),v1140,v1118)
if R.bin("!=",v1141,"") then
do return R.bin("+",R.bin("+",R.bin("+","R.call(",v1141),R.call(v890,R.get(v1117,R.num("2")),v1118)),")") end
end
end
local v1142 = R.bin("+","v_",R.call(v869,v1140))
if (R.bin(">",R.call(P["len"],v1118),R.num("5")) and R.call(v859,R.get(v1118,R.num("5")),v1140)) then
v1142 = R.assign(v1142,R.bin("+","v_",R.call(v869,v1140)))
else
local v1143 = R.call(v871,v1118,v1140)
if R.bin("!=",v1143,"") then
v1142 = R.assign(v1142,v1143)
else
local v1144 = R.call(v879,v1140,v1118)
if R.bin("!=",v1144,"") then
v1142 = R.assign(v1142,v1144)
elseif R.call(v862,v1140,v1118) then
v1142 = R.assign(v1142,R.bin("+","simp_",v1140))
elseif R.call(v860,v1140) then
v1142 = R.assign(v1142,R.call(v861,v1140))
end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.dot(",R.call(v891,v1139,v1118)),", "),R.call(v881,v1140)),", "),v1142),R.call(v890,R.get(v1117,R.num("2")),v1118)),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v891,v1138,v1118)),R.call(v890,R.get(v1117,R.num("2")),v1118)),")") end
end
if R.bin("==",v1119,"closure") then
do return R.call(v889,v1117,v1118) end
end
if R.bin("==",v1119,"maplit") then
local v1145 = R.get(v1117,R.num("1"))
local v1146 = R.get(v1117,R.num("2"))
local v1147 = R.get(v1117,R.num("3"))
local v1148 = R.list()
local v1149 = R.num("0")
while R.bin("<",v1149,R.call(P["len"],v1146)) do
R.call(P["push_back"],v1148,R.call(v891,R.get(v1146,v1149),v1118))
R.call(P["push_back"],v1148,R.call(v891,R.get(v1147,v1149),v1118))
v1149 = R.assign(v1149,R.bin("+",v1149,R.num("1")))
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.map(",R.call(v881,v1145)),",{"),R.call(P["join"],v1148,",")),"})") end
end
if R.bin("==",v1119,"ifexpr") then
do return R.call(v898,v1117,v1118) end
end
if R.bin("==",v1119,"matchexpr") then
do return R.call(v899,v1117,v1118) end
end
if R.bin("==",v1119,"loopexpr") then
do return R.call(v900,v1117,v1118) end
end
if R.bin("==",v1119,"unary") then
local v1150 = R.get(v1117,R.num("1"))
local v1151 = R.call(v891,R.get(v1117,R.num("2")),v1118)
if (R.bin("==",v1150,"not") or R.bin("==",v1150,"!")) then
do return R.bin("+",R.bin("+","(not ",v1151),")") end
end
if R.bin("==",v1150,"-") then
do return R.bin("+",R.bin("+","R.neg(",v1151),")") end
end
do return v1151 end
end
if R.bin("==",v1119,"binary") then
local v1152 = R.get(v1117,R.num("1"))
local v1153 = R.call(v891,R.get(v1117,R.num("2")),v1118)
local v1154 = R.call(v891,R.get(v1117,R.num("3")),v1118)
if (R.bin("==",v1152,"and") or R.bin("==",v1152,"&&")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1153)," and "),v1154),")") end
end
if (R.bin("==",v1152,"or") or R.bin("==",v1152,"||")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1153)," or "),v1154),")") end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.bin(",R.call(v881,v1152)),", "),v1153),", "),v1154),")") end
end
do return "R.None" end

end
return R.None
end end
error("no matching clause for cg_expr") end)
v857["cg_expr"] = v891
v892 = R.fn("cg_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1155 = R.patternArg(A,K,0,"lines")
local v1156 = R.patternArg(A,K,1,"stmts")
local v1157 = R.patternArg(A,K,2,"level")
local v1158 = R.patternArg(A,K,3,"ctx")

do
for v1159 in R.iter(v1156) do
if true then
local v1160 = v1159

R.call(v896,v1155,v1160,v1157,v1158)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_body") end)
v857["cg_body"] = v892
v893 = R.fn("cg_go_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1161 = R.patternArg(A,K,0,"lines")
local v1162 = R.patternArg(A,K,1,"node")
local v1163 = R.patternArg(A,K,2,"level")
local v1164 = R.patternArg(A,K,3,"ctx")

do
local v1165 = R.call(v887,v1163)
if R.bin("==",R.get(v1162,R.num("0")),"call") then
local v1166 = R.get(v1162,R.num("1"))
local v1167 = R.get(v1162,R.num("2"))
if R.bin("==",R.get(v1166,R.num("0")),"field") then
local v1168 = R.get(v1166,R.num("1"))
local v1169 = R.get(v1166,R.num("2"))
local v1170 = R.bin("+","v_",R.call(v869,v1169))
if (R.bin(">",R.call(P["len"],v1164),R.num("5")) and R.call(v859,R.get(v1164,R.num("5")),v1169)) then
v1170 = R.assign(v1170,R.bin("+","v_",R.call(v869,v1169)))
else
local v1171 = R.call(v871,v1164,v1169)
if R.bin("!=",v1171,"") then
v1170 = R.assign(v1170,v1171)
else
local v1172 = R.call(v879,v1169,v1164)
if R.bin("!=",v1172,"") then
v1170 = R.assign(v1170,v1172)
elseif R.call(v862,v1169,v1164) then
v1170 = R.assign(v1170,R.bin("+","simp_",v1169))
elseif R.call(v860,v1169) then
v1170 = R.assign(v1170,R.call(v861,v1169))
end
end
end
R.call(P["push_back"],v1161,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1165,"R.spawn(R.dot, "),R.call(v891,v1168,v1164)),", "),R.call(v881,v1169)),", "),v1170),R.call(v890,v1167,v1164)),")"))
else
R.call(P["push_back"],v1161,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1165,"R.spawn(R.call, "),R.call(v891,v1166,v1164)),R.call(v890,v1167,v1164)),")"))
end
else
R.call(P["push_back"],v1161,R.bin("+",R.bin("+",R.bin("+",v1165,"R.spawn(R.call, "),R.call(v891,v1162,v1164)),")"))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_go_stmt") end)
v857["cg_go_stmt"] = v893
v894 = R.fn("cg_select",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1173 = R.patternArg(A,K,0,"lines")
local v1174 = R.patternArg(A,K,1,"node")
local v1175 = R.patternArg(A,K,2,"level")
local v1176 = R.patternArg(A,K,3,"ctx")

do
local v1177 = R.call(v887,v1175)
local v1178 = R.call(v887,R.bin("+",v1175,R.num("1")))
local v1179 = R.get(v1174,R.num("1"))
R.call(P["push_back"],v1173,R.bin("+",v1177,"do"))
R.call(P["push_back"],v1173,R.bin("+",v1178,"local _cases = {}"))
local v1180 = R.num("1")
local v1181 = false
local v1182 = R.list()
for v1183 in R.iter(v1179) do
if true then
local v1184 = v1183

if R.bin("==",R.get(v1184,R.num("0")),"default") then
v1181 = R.assign(v1181,true)
v1182 = R.assign(v1182,R.get(v1184,R.num("1")))
else
if R.bin("==",R.get(v1184,R.num("0")),"recv") then
R.call(P["push_back"],v1173,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1178,"_cases["),R.call(R["str"],v1180)),"] = {\"recv\", "),R.call(v891,R.get(v1184,R.num("2")),v1176)),"}"))
else
R.call(P["push_back"],v1173,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1178,"_cases["),R.call(R["str"],v1180)),"] = {\"send\", "),R.call(v891,R.get(v1184,R.num("1")),v1176)),", "),R.call(v891,R.get(v1184,R.num("2")),v1176)),"}"))
end
v1180 = R.assign(v1180,R.bin("+",v1180,R.num("1")))
end
end end
local v1185 = "false"
if v1181 then
v1185 = R.assign(v1185,"true")
end
R.call(P["push_back"],v1173,R.bin("+",R.bin("+",R.bin("+",v1178,"local _idx, _val = R.select(_cases, "),v1185),")"))
local v1186 = true
local v1187 = R.num("1")
for v1188 in R.iter(v1179) do
if true then
local v1189 = v1188

if R.bin("!=",R.get(v1189,R.num("0")),"default") then
if v1186 then
R.call(P["push_back"],v1173,R.bin("+",R.bin("+",R.bin("+",v1178,"if _idx == "),R.call(R["str"],v1187))," then"))
v1186 = R.assign(v1186,false)
else
R.call(P["push_back"],v1173,R.bin("+",R.bin("+",R.bin("+",v1178,"elseif _idx == "),R.call(R["str"],v1187))," then"))
end
if (R.bin("==",R.get(v1189,R.num("0")),"recv") and R.bin("!=",R.get(v1189,R.num("1")),"")) then
R.call(P["push_back"],v1173,R.bin("+",R.bin("+",R.bin("+",R.call(v887,R.bin("+",v1175,R.num("2"))),"local v_"),R.call(v869,R.get(v1189,R.num("1"))))," = (function(v) if v==nil then return R.None end return v end)(_val)"))
end
R.call(v892,v1173,R.get(v1189,R.num("3")),R.bin("+",v1175,R.num("2")),v1176)
v1187 = R.assign(v1187,R.bin("+",v1187,R.num("1")))
end
end end
if v1181 then
if v1186 then
R.call(v892,v1173,v1182,R.bin("+",v1175,R.num("1")),v1176)
else
R.call(P["push_back"],v1173,R.bin("+",v1178,"else"))
R.call(v892,v1173,v1182,R.bin("+",v1175,R.num("2")),v1176)
end
end
if (not v1186) then
R.call(P["push_back"],v1173,R.bin("+",v1178,"end"))
end
R.call(P["push_back"],v1173,R.bin("+",v1177,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_select") end)
v857["cg_select"] = v894
v895 = R.fn("cg_target_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1190 = R.patternArg(A,K,0,"node")
local v1191 = R.patternArg(A,K,1,"ctx")

do
local v1192 = R.get(v1190,R.num("0"))
if R.bin("==",v1192,"var") then
do return R.call(v891,v1190,v1191) end
end
if R.bin("==",v1192,"field") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v895,R.get(v1190,R.num("1")),v1191)),", R.atom("),R.call(v881,R.get(v1190,R.num("2")))),"))") end
end
if R.bin("==",v1192,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v895,R.get(v1190,R.num("1")),v1191)),", "),R.call(v891,R.get(v1190,R.num("2")),v1191)),")") end
end
R.call(v352["fail"],"unsupported assignment target")
do return "nil" end

end
return R.None
end end
error("no matching clause for cg_target_get") end)
v857["cg_target_get"] = v895
v896 = R.fn("cg_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1193 = R.patternArg(A,K,0,"lines")
local v1194 = R.patternArg(A,K,1,"node")
local v1195 = R.patternArg(A,K,2,"level")
local v1196 = R.patternArg(A,K,3,"ctx")

do
local v1197 = R.call(v887,v1195)
local v1198 = R.get(v1194,R.num("0"))
if R.bin("==",v1198,"decl") then
if R.bin("==",v1195,R.num("0")) then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1197,"v_"),R.call(v869,R.get(v1194,R.num("1"))))," = "),R.call(v891,R.get(v1194,R.num("2")),v1196)))
else
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1197,"local v_"),R.call(v869,R.get(v1194,R.num("1"))))," = "),R.call(v891,R.get(v1194,R.num("2")),v1196)))
end
elseif R.bin("==",v1198,"decl_typed") then
local v1199 = R.call(v723["type_encode"],R.get(v1194,R.num("2")),R.call(v868,v1196,R.num("9")),R.call(v868,v1196,R.num("7")))
local v1200 = R.call(v723["type_display"],R.get(v1194,R.num("2")),R.call(v868,v1196,R.num("9")),R.call(v868,v1196,R.num("7")))
local v1201 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",R.call(v891,R.get(v1194,R.num("3")),v1196)),","),R.call(v881,v1199)),",nil,"),R.call(v881,v1200)),")")
if R.bin("==",v1195,R.num("0")) then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1197,"v_"),R.call(v869,R.get(v1194,R.num("1"))))," = "),v1201))
else
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1197,"local v_"),R.call(v869,R.get(v1194,R.num("1"))))," = "),v1201))
end
elseif R.bin("==",v1198,"destructure") then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",v1197,"local _destructure = "),R.call(v891,R.get(v1194,R.num("2")),v1196)))
local v1202 = R.list()
local v1203 = R.call(v904,R.get(v1194,R.num("1")),"_destructure",v1202,v1196)
if R.bin("!=",R.get(v1203,R.num("0")),"true") then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1197,"if not ("),R.get(v1203,R.num("0"))),") then error("),R.call(v881,"pattern match failed")),") end"))
end
for v1204 in R.iter(R.get(v1203,R.num("1"))) do
if true then
local v1205 = v1204

R.call(P["push_back"],v1193,R.bin("+",v1197,v1205))
end end
elseif R.bin("==",v1198,"labeled") then
R.call(P["push_back"],v1193,R.bin("+",v1197,"do"))
R.call(P["push_back"],v1193,R.bin("+",v1197,"    local unused = (function()"))
local v1206 = R.call(v877,v1196,R.get(v1194,R.num("1")))
R.call(v892,v1193,R.get(v1194,R.num("2")),R.bin("+",v1195,R.num("2")),v1206)
R.call(P["push_back"],v1193,R.bin("+",v1197,"    end)()"))
R.call(P["push_back"],v1193,R.bin("+",v1197,"end"))
elseif R.bin("==",v1198,"break_label") then
if R.call(v878,v1196,R.get(v1194,R.num("1"))) then
R.call(P["push_back"],v1193,R.bin("+",v1197,"do return end"))
else
R.call(v352["fail"],R.bin("+","unknown break label ",R.get(v1194,R.num("1"))))
end
elseif R.bin("==",v1198,"assign") then
local v1207 = R.get(v1194,R.num("1"))
if R.bin("==",R.get(v1207,R.num("0")),"var") then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1197,"v_"),R.call(v869,R.get(v1207,R.num("1"))))," = "),R.call(v891,R.get(v1194,R.num("2")),v1196)))
elseif R.bin("==",R.get(v1207,R.num("0")),"index") then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1197,"R.set("),R.call(v895,R.get(v1207,R.num("1")),v1196)),", "),R.call(v891,R.get(v1207,R.num("2")),v1196)),", "),R.call(v891,R.get(v1194,R.num("2")),v1196)),")"))
elseif R.bin("==",R.get(v1207,R.num("0")),"field") then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1197,"R.set("),R.call(v895,R.get(v1207,R.num("1")),v1196)),", R.atom("),R.call(v881,R.get(v1207,R.num("2")))),"), "),R.call(v891,R.get(v1194,R.num("2")),v1196)),")"))
else
R.call(v352["fail"],"unsupported assignment target")
end
elseif R.bin("==",v1198,"expr") then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",v1197,"do local unused = "),R.call(v891,R.get(v1194,R.num("1")),v1196))," end"))
elseif R.bin("==",v1198,"return") then
local v1208 = R.call(v891,R.get(v1194,R.num("1")),v1196)
if R.bin(">",R.call(P["len"],R.call(v868,v1196,R.num("8"))),R.num("0")) then
local v1209 = R.call(v723["type_encode"],R.get(v1196,R.num("8")),R.call(v868,v1196,R.num("9")),R.call(v868,v1196,R.num("7")))
local v1210 = R.call(v723["type_display"],R.get(v1196,R.num("8")),R.call(v868,v1196,R.num("9")),R.call(v868,v1196,R.num("7")))
v1208 = R.assign(v1208,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",v1208),","),R.call(v881,v1209)),",G,"),R.call(v881,v1210)),")"))
end
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",v1197,"do return "),v1208)," end"))
elseif R.bin("==",v1198,"break") then
R.call(P["push_back"],v1193,R.bin("+",v1197,"do break end"))
elseif R.bin("==",v1198,"break_value") then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",v1197,"do _result = "),R.call(v891,R.get(v1194,R.num("1")),v1196)),"; break end"))
elseif R.bin("==",v1198,"send") then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1197,"R.send("),R.call(v891,R.get(v1194,R.num("1")),v1196)),", "),R.call(v891,R.get(v1194,R.num("2")),v1196)),")"))
elseif R.bin("==",v1198,"go") then
R.call(v893,v1193,R.get(v1194,R.num("1")),v1195,v1196)
elseif R.bin("==",v1198,"yield") then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",v1197,"emitValue("),R.call(v891,R.get(v1194,R.num("1")),v1196)),")"))
elseif R.bin("==",v1198,"select") then
R.call(v894,v1193,v1194,v1195,v1196)
elseif R.bin("==",v1198,"if") then
local v1211 = R.get(v1194,R.num("1"))
local v1212 = R.get(v1194,R.num("2"))
local v1213 = true
for v1214 in R.iter(v1211) do
if true then
local v1215 = v1214

if v1213 then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",v1197,"if "),R.call(v891,R.get(v1215,R.num("0")),v1196))," then"))
v1213 = R.assign(v1213,false)
else
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",v1197,"elseif "),R.call(v891,R.get(v1215,R.num("0")),v1196))," then"))
end
R.call(v892,v1193,R.get(v1215,R.num("1")),R.bin("+",v1195,R.num("1")),v1196)
end end
if R.bin(">",R.call(P["len"],v1212),R.num("0")) then
R.call(P["push_back"],v1193,R.bin("+",v1197,"else"))
R.call(v892,v1193,v1212,R.bin("+",v1195,R.num("1")),v1196)
end
R.call(P["push_back"],v1193,R.bin("+",v1197,"end"))
elseif R.bin("==",v1198,"while") then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",v1197,"while "),R.call(v891,R.get(v1194,R.num("1")),v1196))," do"))
R.call(v892,v1193,R.get(v1194,R.num("2")),R.bin("+",v1195,R.num("1")),v1196)
R.call(P["push_back"],v1193,R.bin("+",v1197,"end"))
elseif R.bin("==",v1198,"for") then
local v1216 = R.call(v891,R.get(v1194,R.num("2")),v1196)
if (R.bin(">",R.call(P["len"],v1194),R.num("4")) and R.get(v1194,R.num("4"))) then
v1216 = R.assign(v1216,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1216),")"))
end
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",v1197,"for _item in R.iter("),v1216),") do"))
local v1217 = R.list()
local v1218 = R.call(v904,R.get(v1194,R.num("1")),"_item",v1217,v1196)
if R.bin("!=",R.get(v1218,R.num("0")),"true") then
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",v1197,"    if "),R.get(v1218,R.num("0")))," then"))
for v1219 in R.iter(R.get(v1218,R.num("1"))) do
if true then
local v1220 = v1219

R.call(P["push_back"],v1193,R.bin("+",R.bin("+",v1197,"        "),v1220))
end end
R.call(v892,v1193,R.get(v1194,R.num("3")),R.bin("+",v1195,R.num("2")),v1196)
R.call(P["push_back"],v1193,R.bin("+",v1197,"    end"))
else
for v1221 in R.iter(R.get(v1218,R.num("1"))) do
if true then
local v1222 = v1221

R.call(P["push_back"],v1193,R.bin("+",R.bin("+",v1197,"    "),v1222))
end end
R.call(v892,v1193,R.get(v1194,R.num("3")),R.bin("+",v1195,R.num("1")),v1196)
end
R.call(P["push_back"],v1193,R.bin("+",v1197,"end"))
elseif (R.bin("==",v1198,"fun") or R.bin("==",v1198,"op")) then
if R.bin("==",R.get(v1194,R.num("0")),"fun") then
local v1223 = R.bin("+","v_",R.call(v869,R.get(v1194,R.num("1"))))
R.call(v863,R.get(v1196,R.num("5")),R.get(v1194,R.num("1")))
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",v1197,"local "),v1223))
R.call(v912,v1193,v1194,v1223,v1196)
end
elseif R.bin("==",v1198,"mod") then
local v1224 = R.call(v873,v1196,R.get(v1194,R.num("1")))
if R.bin("==",v1224,"") then
v1224 = R.assign(v1224,R.call(v875,v1196,"mod"))
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",v1197,"local "),v1224))
end
R.call(v872,v1196,R.get(v1194,R.num("1")),v1224)
R.call(P["push_back"],v1193,R.bin("+",v1197,"do"))
R.call(P["push_back"],v1193,R.bin("+",R.bin("+",R.bin("+",v1197,"    "),v1224)," = {__module=true}"))
local v1225 = R.list()
R.call(v866,R.get(v1194,R.num("2")),v1225)
local v1226 = R.call(v876,v1196,v1225)
R.set(v1226,R.num("12"),R.list())
R.call(v911,v1193,v1224,R.get(v1194,R.num("2")),R.bin("+",v1195,R.num("1")),v1226)
R.call(P["push_back"],v1193,R.bin("+",v1197,"end"))
elseif R.bin("==",v1198,"use") then
R.call(v910,R.get(v1194,R.num("1")),v1196)
elseif R.bin("==",v1198,"use_legacy") then
do return R["None"] end
elseif R.bin("==",v1198,"typedef") then
do return R["None"] end
else
R.call(v352["fail"],R.bin("+","unsupported statement ",v1198))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_stmt") end)
v857["cg_stmt"] = v896
v897 = R.fn("cg_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1227 = R.patternArg(A,K,0,"lines")
local v1228 = R.patternArg(A,K,1,"stmts")
local v1229 = R.patternArg(A,K,2,"level")
local v1230 = R.patternArg(A,K,3,"ctx")

do
local v1231 = R.num("0")
while R.bin("<",v1231,R.call(P["len"],v1228)) do
if (R.bin("==",v1231,R.bin("-",R.call(P["len"],v1228),R.num("1"))) and R.bin("==",R.get(R.get(v1228,v1231),R.num("0")),"expr")) then
R.call(P["push_back"],v1227,R.bin("+",R.bin("+",R.bin("+",R.call(v887,v1229),"do return "),R.call(v891,R.get(R.get(v1228,v1231),R.num("1")),v1230))," end"))
else
R.call(v896,v1227,R.get(v1228,v1231),v1229,v1230)
end
v1231 = R.assign(v1231,R.bin("+",v1231,R.num("1")))
end
R.call(P["push_back"],v1227,R.bin("+",R.call(v887,v1229),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_branch_body") end)
v857["cg_branch_body"] = v897
v898 = R.fn("cg_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1232 = R.patternArg(A,K,0,"node")
local v1233 = R.patternArg(A,K,1,"ctx")

do
local v1234 = R.list("(function()")
local v1235 = R.get(v1232,R.num("1"))
local v1236 = R.get(v1232,R.num("2"))
local v1237 = true
for v1238 in R.iter(v1235) do
if true then
local v1239 = v1238

if v1237 then
R.call(P["push_back"],v1234,R.bin("+",R.bin("+","    if ",R.call(v891,R.get(v1239,R.num("0")),v1233))," then"))
v1237 = R.assign(v1237,false)
else
R.call(P["push_back"],v1234,R.bin("+",R.bin("+","    elseif ",R.call(v891,R.get(v1239,R.num("0")),v1233))," then"))
end
R.call(v897,v1234,R.get(v1239,R.num("1")),R.num("2"),v1233)
end end
if R.bin(">",R.call(P["len"],v1236),R.num("0")) then
R.call(P["push_back"],v1234,"    else")
R.call(v897,v1234,v1236,R.num("2"),v1233)
end
R.call(P["push_back"],v1234,"    end")
R.call(P["push_back"],v1234,"    do return R.None end")
R.call(P["push_back"],v1234,"end)()")
do return R.call(P["join"],v1234,"\n") end

end
return R.None
end end
error("no matching clause for cg_if_expr") end)
v857["cg_if_expr"] = v898
v899 = R.fn("cg_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1240 = R.patternArg(A,K,0,"node")
local v1241 = R.patternArg(A,K,1,"ctx")

do
local v1242 = R.list("(function()")
local v1243 = R.get(v1240,R.num("1"))
local v1244 = R.call(v891,R.get(v1243,R.num("0")),v1241)
if R.bin(">",R.call(P["len"],v1243),R.num("1")) then
local v1245 = R.list()
for v1246 in R.iter(v1243) do
if true then
local v1247 = v1246

R.call(P["push_back"],v1245,R.call(v891,v1247,v1241))
end end
v1244 = R.assign(v1244,R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1245,", ")),")"))
end
R.call(P["push_back"],v1242,R.bin("+","    local _match_val = ",v1244))
for v1248 in R.iter(R.get(v1240,R.num("2"))) do
if true then
local v1249 = v1248

local v1250 = R.get(v1249,R.num("0"))
local v1251 = R.get(v1249,R.num("1"))
local v1252 = R.get(v1249,R.num("2"))
local v1253 = R.list()
local v1254 = R.call(v904,v1250,"_match_val",v1253,v1241)
local v1255 = R.get(v1254,R.num("0"))
local v1256 = R.get(v1254,R.num("1"))
R.call(P["push_back"],v1242,R.bin("+",R.bin("+","    if ",v1255)," then"))
for v1257 in R.iter(v1256) do
if true then
local v1258 = v1257

R.call(P["push_back"],v1242,R.bin("+","        ",v1258))
end end
if R.bin(">",R.call(P["len"],v1251),R.num("0")) then
R.call(P["push_back"],v1242,R.bin("+",R.bin("+","        if ",R.call(v891,R.get(v1251,R.num("0")),v1241))," then"))
R.call(v897,v1242,v1252,R.num("3"),v1241)
R.call(P["push_back"],v1242,"        end")
else
R.call(v897,v1242,v1252,R.num("2"),v1241)
end
R.call(P["push_back"],v1242,"    end")
end end
R.call(P["push_back"],v1242,"    do return R.None end")
R.call(P["push_back"],v1242,"end)()")
do return R.call(P["join"],v1242,"\n") end

end
return R.None
end end
error("no matching clause for cg_match_expr") end)
v857["cg_match_expr"] = v899
v900 = R.fn("cg_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1259 = R.patternArg(A,K,0,"node")
local v1260 = R.patternArg(A,K,1,"ctx")

do
local v1261 = R.list("(function()","    local _result = R.None")
local v1262 = R.get(v1259,R.num("1"))
local v1263 = R.get(v1259,R.num("2"))
local v1264 = R.get(v1259,R.num("3"))
local v1265 = R.get(v1259,R.num("4"))
local v1266 = R.get(v1259,R.num("5"))
if R.bin("==",v1262,"while") then
R.call(P["push_back"],v1261,R.bin("+",R.bin("+","    while ",R.call(v891,v1263,v1260))," do"))
R.call(v892,v1261,v1266,R.num("2"),v1260)
R.call(P["push_back"],v1261,"    end")
elseif R.bin("==",v1262,"loop") then
R.call(P["push_back"],v1261,"    while true do")
R.call(v892,v1261,v1266,R.num("2"),v1260)
R.call(P["push_back"],v1261,"    end")
else
local v1267 = R.call(v891,v1265,v1260)
if R.bin("==",v1262,"efor") then
v1267 = R.assign(v1267,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1267),")"))
end
R.call(P["push_back"],v1261,R.bin("+",R.bin("+","    for _item in R.iter(",v1267),") do"))
local v1268 = R.list()
local v1269 = R.call(v904,v1264,"_item",v1268,v1260)
local v1270 = R.get(v1269,R.num("0"))
local v1271 = R.get(v1269,R.num("1"))
if R.bin("!=",v1270,"true") then
R.call(P["push_back"],v1261,R.bin("+",R.bin("+","        if ",v1270)," then"))
for v1272 in R.iter(v1271) do
if true then
local v1273 = v1272

R.call(P["push_back"],v1261,R.bin("+","            ",v1273))
end end
R.call(v892,v1261,v1266,R.num("3"),v1260)
R.call(P["push_back"],v1261,"        end")
else
for v1274 in R.iter(v1271) do
if true then
local v1275 = v1274

R.call(P["push_back"],v1261,R.bin("+","        ",v1275))
end end
R.call(v892,v1261,v1266,R.num("2"),v1260)
end
R.call(P["push_back"],v1261,"    end")
end
R.call(P["push_back"],v1261,"    do return _result end")
R.call(P["push_back"],v1261,"end)()")
do return R.call(P["join"],v1261,"\n") end

end
return R.None
end end
error("no matching clause for cg_loop_expr") end)
v857["cg_loop_expr"] = v900
v901 = R.fn("seen_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"seen","name"},false,false) then
local v1276 = R.patternArg(A,K,0,"seen")
local v1277 = R.patternArg(A,K,1,"name")

do
for v1278 in R.iter(v1276) do
if true then
local v1279 = v1278

if R.bin("==",R.get(v1279,R.num("0")),v1277) then
do return R.get(v1279,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for seen_find") end)
v857["seen_find"] = v901
v902 = R.fn("unwrap_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1280 = R.patternArg(A,K,0,"pat")

do
if R.bin("==",R.get(v1280,R.num("0")),"pann") then
do return R.call(v902,R.get(v1280,R.num("1"))) end
end
do return v1280 end

end
return R.None
end end
error("no matching clause for unwrap_pattern") end)
v857["unwrap_pattern"] = v902
v903 = R.fn("pat_arg_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1281 = R.patternArg(A,K,0,"pat")

do
local v1282 = R.call(v902,v1281)
if R.bin("==",R.get(v1282,R.num("0")),"pvar") then
do return R.call(v881,R.get(v1282,R.num("1"))) end
end
do return "false" end

end
return R.None
end end
error("no matching clause for pat_arg_name") end)
v857["pat_arg_name"] = v903
v904 = R.fn("pat_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","val","seen","ctx"},false,false) then
local v1283 = R.patternArg(A,K,0,"pat")
local v1284 = R.patternArg(A,K,1,"val")
local v1285 = R.patternArg(A,K,2,"seen")
local v1286 = R.patternArg(A,K,3,"ctx")

do
local v1287 = R.get(v1283,R.num("0"))
if R.bin("==",v1287,"pann") then
local v1288 = R.call(v723["type_encode"],R.get(v1283,R.num("2")),R.call(v868,v1286,R.num("9")),R.call(v868,v1286,R.num("7")))
local v1289 = R.call(v904,R.get(v1283,R.num("1")),v1284,v1285,v1286)
local v1290 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternTyped(",v1284),", "),R.call(v881,v1288)),", G)")
if R.bin("!=",R.get(v1289,R.num("0")),"true") then
v1290 = R.assign(v1290,R.bin("+",R.bin("+",v1290," and "),R.get(v1289,R.num("0"))))
end
do return R.list(v1290,R.get(v1289,R.num("1"))) end
end
if R.bin("==",v1287,"pwild") then
do return R.list("true",R.list()) end
end
if R.bin("==",v1287,"pvar") then
local v1291 = R.get(v1283,R.num("1"))
local v1292 = R.call(v901,v1285,v1291)
if R.bin("!=",v1292,"") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1284),", "),v1292),")"),R.list()) end
end
R.call(P["push_back"],v1285,R.list(v1291,v1284))
do return R.list("true",R.list(R.bin("+",R.bin("+",R.bin("+","local v_",R.call(v869,v1291))," = "),v1284))) end
end
if R.bin("==",v1287,"plit") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1284),", "),R.call(v891,R.get(v1283,R.num("1")),v1286)),")"),R.list()) end
end
if R.bin("==",v1287,"pprefix") then
local v1293 = R.call(v891,R.get(v1283,R.num("1")),v1286)
local v1294 = R.call(v904,R.get(v1283,R.num("2")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternAfter(",v1284),", "),v1293),")"),v1285,v1286)
local v1295 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternPrefix(",v1284),", "),v1293),")")
if R.bin("!=",R.get(v1294,R.num("0")),"true") then
v1295 = R.assign(v1295,R.bin("+",R.bin("+",v1295," and "),R.get(v1294,R.num("0"))))
end
do return R.list(v1295,R.get(v1294,R.num("1"))) end
end
if R.bin("==",v1287,"plist") then
local v1296 = R.get(v1283,R.num("1"))
local v1297 = R.get(v1283,R.num("2"))
local v1298 = R.list()
local v1299 = R.list()
if R.bin(">",R.call(P["len"],v1297),R.num("0")) then
R.call(P["push_back"],v1298,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternList(",v1284),", "),R.call(R["str"],R.call(P["len"],v1296))),")"))
else
R.call(P["push_back"],v1298,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1284),", "),R.call(v881,"List")),", "),R.call(R["str"],R.call(P["len"],v1296))),")"))
end
R.call(P["push_back"],v1298,R.bin("+",R.bin("+","R.patternShape(",v1284),", false)"))
local v1300 = R.num("0")
for v1301 in R.iter(v1296) do
if true then
local v1302 = v1301

local v1303 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1284),", "),R.call(R["str"],v1300)),")")
local v1304 = R.call(v904,v1302,v1303,v1285,v1286)
if R.bin("!=",R.get(v1304,R.num("0")),"true") then
R.call(P["push_back"],v1298,R.get(v1304,R.num("0")))
end
for v1305 in R.iter(R.get(v1304,R.num("1"))) do
if true then
local v1306 = v1305

R.call(P["push_back"],v1299,v1306)
end end
v1300 = R.assign(v1300,R.bin("+",v1300,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1297),R.num("0")) then
local v1307 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternRest(",v1284),", "),R.call(R["str"],R.call(P["len"],v1296))),")")
local v1308 = R.call(v904,R.get(v1297,R.num("0")),v1307,v1285,v1286)
if R.bin("!=",R.get(v1308,R.num("0")),"true") then
R.call(P["push_back"],v1298,R.get(v1308,R.num("0")))
end
for v1309 in R.iter(R.get(v1308,R.num("1"))) do
if true then
local v1310 = v1309

R.call(P["push_back"],v1299,v1310)
end end
end
do return R.list(R.call(P["join"],v1298," and "),v1299) end
end
if (R.bin("==",v1287,"ptag") or R.bin("==",v1287,"ptuple")) then
local v1311 = "Tuple"
local v1312 = false
if R.bin("==",v1287,"ptag") then
v1311 = R.assign(v1311,R.get(v1283,R.num("1")))
v1312 = R.assign(v1312,true)
end
local v1313 = R.get(v1283,R.num("1"))
if R.bin("==",v1287,"ptag") then
v1313 = R.assign(v1313,R.get(v1283,R.num("2")))
end
local v1314 = R.list()
local v1315 = R.list()
R.call(P["push_back"],v1314,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1284),", "),R.call(v881,v1311)),", "),R.call(R["str"],R.call(P["len"],v1313))),")"))
if v1312 then
R.call(P["push_back"],v1314,R.bin("+",R.bin("+","R.patternShape(",v1284),", true)"))
else
R.call(P["push_back"],v1314,R.bin("+",R.bin("+","R.patternShape(",v1284),", false)"))
end
local v1316 = R.num("0")
for v1317 in R.iter(v1313) do
if true then
local v1318 = v1317

local v1319 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1284),", "),R.call(R["str"],v1316)),")")
local v1320 = R.call(v904,v1318,v1319,v1285,v1286)
if R.bin("!=",R.get(v1320,R.num("0")),"true") then
R.call(P["push_back"],v1314,R.get(v1320,R.num("0")))
end
for v1321 in R.iter(R.get(v1320,R.num("1"))) do
if true then
local v1322 = v1321

R.call(P["push_back"],v1315,v1322)
end end
v1316 = R.assign(v1316,R.bin("+",v1316,R.num("1")))
end end
do return R.list(R.call(P["join"],v1314," and "),v1315) end
end
if R.bin("==",v1287,"pmap") then
local v1323 = R.get(v1283,R.num("1"))
local v1324 = R.get(v1283,R.num("2"))
local v1325 = R.get(v1283,R.num("3"))
local v1326 = R.list()
local v1327 = R.list()
R.call(P["push_back"],v1326,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternMap(",v1284),", "),R.call(v881,v1323)),")"))
local v1328 = R.num("0")
while R.bin("<",v1328,R.call(P["len"],v1324)) do
local v1329 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1284),", "),R.call(v891,R.get(v1324,v1328),v1286)),")")
R.call(P["push_back"],v1326,R.bin("+",v1329," ~= nil"))
local v1330 = R.call(v904,R.get(v1325,v1328),v1329,v1285,v1286)
if R.bin("!=",R.get(v1330,R.num("0")),"true") then
R.call(P["push_back"],v1326,R.get(v1330,R.num("0")))
end
for v1331 in R.iter(R.get(v1330,R.num("1"))) do
if true then
local v1332 = v1331

R.call(P["push_back"],v1327,v1332)
end end
v1328 = R.assign(v1328,R.bin("+",v1328,R.num("1")))
end
do return R.list(R.call(P["join"],v1326," and "),v1327) end
end
do return R.list("true",R.list()) end

end
return R.None
end end
error("no matching clause for pat_code") end)
v857["pat_code"] = v904
v905 = R.fn("stmts_have_yield",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1333 = R.patternArg(A,K,0,"stmts")

do
for v1334 in R.iter(v1333) do
if true then
local v1335 = v1334

local v1336 = R.get(v1335,R.num("0"))
if R.bin("==",v1336,"yield") then
do return true end
end
if R.bin("==",v1336,"if") then
for v1337 in R.iter(R.get(v1335,R.num("1"))) do
if true then
local v1338 = v1337

if R.call(v905,R.get(v1338,R.num("1"))) then
do return true end
end
end end
if R.call(v905,R.get(v1335,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1336,"while") then
if R.call(v905,R.get(v1335,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1336,"for") then
if R.call(v905,R.get(v1335,R.num("3"))) then
do return true end
end
elseif R.bin("==",v1336,"labeled") then
if R.call(v905,R.get(v1335,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1336,"select") then
for v1339 in R.iter(R.get(v1335,R.num("1"))) do
if true then
local v1340 = v1339

if (R.bin("==",R.get(v1340,R.num("0")),"recv") or R.bin("==",R.get(v1340,R.num("0")),"send")) then
if R.call(v905,R.get(v1340,R.num("3"))) then
do return true end
end
elseif R.call(v905,R.get(v1340,R.num("1"))) then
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
v857["stmts_have_yield"] = v905
v906 = R.fn("cg_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","clause","level","ctx"},false,false) then
local v1341 = R.patternArg(A,K,0,"lines")
local v1342 = R.patternArg(A,K,1,"clause")
local v1343 = R.patternArg(A,K,2,"level")
local v1344 = R.patternArg(A,K,3,"ctx")

do
local v1345 = R.get(v1342,R.num("0"))
local v1346 = R.get(v1342,R.num("2"))
local v1347 = R.get(v1342,R.num("3"))
local v1348 = R.list()
local v1349 = R.list()
if R.bin(">",R.call(P["len"],v1342),R.num("6")) then
v1348 = R.assign(v1348,R.get(v1342,R.num("6")))
end
if R.bin(">",R.call(P["len"],v1342),R.num("7")) then
v1349 = R.assign(v1349,R.get(v1342,R.num("7")))
end
local v1350 = R.list()
for v1351 in R.iter(v1345) do
if true then
local v1352 = v1351

R.call(P["push_back"],v1350,R.call(v903,v1352))
end end
local v1353 = R.bin("+",R.bin("+","{",R.call(P["join"],v1350,", ")),"}")
local v1354 = R.list()
local v1355 = R.list()
local v1356 = R.list()
local v1357 = "false"
if R.bin(">",R.call(P["len"],v1348),R.num("0")) then
v1357 = R.assign(v1357,"true")
end
local v1358 = "false"
if R.bin(">",R.call(P["len"],v1349),R.num("0")) then
v1358 = R.assign(v1358,"true")
end
R.call(P["push_back"],v1354,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1353),","),v1357),","),v1358),")"))
local v1359 = R.num("0")
for v1360 in R.iter(v1345) do
if true then
local v1361 = v1360

local v1362 = R.call(v903,v1361)
local v1363 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1359)),", "),v1362),")")
local v1364 = R.call(v904,v1361,v1363,v1356,v1344)
if R.bin("!=",R.get(v1364,R.num("0")),"true") then
R.call(P["push_back"],v1354,R.get(v1364,R.num("0")))
end
for v1365 in R.iter(R.get(v1364,R.num("1"))) do
if true then
local v1366 = v1365

R.call(P["push_back"],v1355,v1366)
end end
v1359 = R.assign(v1359,R.bin("+",v1359,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1348),R.num("0")) then
local v1367 = R.call(v904,v1348,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1345))),")"),v1356,v1344)
if R.bin("!=",R.get(v1367,R.num("0")),"true") then
R.call(P["push_back"],v1354,R.get(v1367,R.num("0")))
end
for v1368 in R.iter(R.get(v1367,R.num("1"))) do
if true then
local v1369 = v1368

R.call(P["push_back"],v1355,v1369)
end end
end
if R.bin(">",R.call(P["len"],v1349),R.num("0")) then
local v1370 = R.call(v904,v1349,R.bin("+",R.bin("+","R.patternKeys(K,",v1353),")"),v1356,v1344)
if R.bin("!=",R.get(v1370,R.num("0")),"true") then
R.call(P["push_back"],v1354,R.get(v1370,R.num("0")))
end
for v1371 in R.iter(R.get(v1370,R.num("1"))) do
if true then
local v1372 = v1371

R.call(P["push_back"],v1355,v1372)
end end
end
local v1373 = R.call(v887,v1343)
local v1374 = R.call(v887,R.bin("+",v1343,R.num("1")))
local v1375 = R.call(v887,R.bin("+",v1343,R.num("2")))
R.call(P["push_back"],v1341,R.bin("+",v1373,"do"))
R.call(P["push_back"],v1341,R.bin("+",v1374,"local G={}"))
R.call(P["push_back"],v1341,R.bin("+",R.bin("+",R.bin("+",v1374,"if "),R.call(P["join"],v1354," and "))," then"))
for v1376 in R.iter(v1355) do
if true then
local v1377 = v1376

R.call(P["push_back"],v1341,R.bin("+",v1375,v1377))
end end
if R.call(v905,v1347) then
if R.bin(">",R.call(P["len"],v1346),R.num("0")) then
R.call(P["push_back"],v1341,R.bin("+",R.bin("+",R.bin("+",v1375,"if "),R.call(v891,R.get(v1346,R.num("0")),v1344))," then"))
R.call(P["push_back"],v1341,R.bin("+",R.call(v887,R.bin("+",v1343,R.num("3"))),"return R.generator(function(emitValue)"))
R.call(v892,v1341,v1347,R.bin("+",v1343,R.num("4")),v1344)
R.call(P["push_back"],v1341,R.bin("+",R.call(v887,R.bin("+",v1343,R.num("3"))),"end)"))
R.call(P["push_back"],v1341,R.bin("+",v1375,"end"))
R.call(P["push_back"],v1341,R.bin("+",v1375,"do return R.None end"))
else
R.call(P["push_back"],v1341,R.bin("+",v1375,"return R.generator(function(emitValue)"))
R.call(v892,v1341,v1347,R.bin("+",v1343,R.num("3")),v1344)
R.call(P["push_back"],v1341,R.bin("+",v1375,"end)"))
end
elseif R.bin(">",R.call(P["len"],v1346),R.num("0")) then
R.call(P["push_back"],v1341,R.bin("+",R.bin("+",R.bin("+",v1375,"if "),R.call(v891,R.get(v1346,R.num("0")),v1344))," then"))
R.call(v892,v1341,v1347,R.bin("+",v1343,R.num("3")),v1344)
R.call(P["push_back"],v1341,R.bin("+",R.call(v887,R.bin("+",v1343,R.num("3"))),"do return R.None end"))
R.call(P["push_back"],v1341,R.bin("+",v1375,"end"))
else
R.call(v892,v1341,v1347,R.bin("+",v1343,R.num("2")),v1344)
R.call(P["push_back"],v1341,R.bin("+",v1375,"do return R.None end"))
end
R.call(P["push_back"],v1341,R.bin("+",v1374,"end"))
R.call(P["push_back"],v1341,R.bin("+",v1373,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_clause") end)
v857["cg_clause"] = v906
v907 = R.fn("cg_wrappers",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","name","clause","level","ctx"},false,false) then
local v1378 = R.patternArg(A,K,0,"lines")
local v1379 = R.patternArg(A,K,1,"name")
local v1380 = R.patternArg(A,K,2,"clause")
local v1381 = R.patternArg(A,K,3,"level")
local v1382 = R.patternArg(A,K,4,"ctx")

do
local v1383 = R.get(v1380,R.num("0"))
local v1384 = R.get(v1380,R.num("1"))
local v1385 = R.call(P["len"],v1383)
local v1386 = R.neg(R.num("1"))
local v1387 = R.num("0")
while R.bin("<",v1387,v1385) do
if (R.bin(">",R.call(P["len"],R.get(v1384,v1387)),R.num("0")) and R.bin("<",v1386,R.num("0"))) then
v1386 = R.assign(v1386,v1387)
end
v1387 = R.assign(v1387,R.bin("+",v1387,R.num("1")))
end
if R.bin("<",v1386,R.num("0")) then
do return R["None"] end
end
local v1388 = v1386
while R.bin("<",v1388,v1385) do
local v1389 = R.list()
local v1390 = R.num("0")
while R.bin("<",v1390,v1388) do
R.call(P["push_back"],v1389,R.call(v903,R.get(v1383,v1390)))
v1390 = R.assign(v1390,R.bin("+",v1390,R.num("1")))
end
local v1391 = R.bin("+",R.bin("+","{",R.call(P["join"],v1389,", ")),"}")
local v1392 = R.list()
local v1393 = R.list()
local v1394 = R.list()
R.call(P["push_back"],v1392,R.bin("+",R.bin("+","R.patternArgs(A,K,",v1391),",false,false)"))
v1390 = R.assign(v1390,R.num("0"))
while R.bin("<",v1390,v1388) do
local v1395 = R.call(v903,R.get(v1383,v1390))
local v1396 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1390)),", "),v1395),")")
local v1397 = R.call(v904,R.get(v1383,v1390),v1396,v1394,v1382)
if R.bin("!=",R.get(v1397,R.num("0")),"true") then
R.call(P["push_back"],v1392,R.get(v1397,R.num("0")))
end
for v1398 in R.iter(R.get(v1397,R.num("1"))) do
if true then
local v1399 = v1398

R.call(P["push_back"],v1393,v1399)
end end
v1390 = R.assign(v1390,R.bin("+",v1390,R.num("1")))
end
local v1400 = R.call(v887,v1381)
local v1401 = R.call(v887,R.bin("+",v1381,R.num("1")))
local v1402 = R.call(v887,R.bin("+",v1381,R.num("2")))
R.call(P["push_back"],v1378,R.bin("+",v1400,"do"))
R.call(P["push_back"],v1378,R.bin("+",v1401,"local G={}"))
R.call(P["push_back"],v1378,R.bin("+",R.bin("+",R.bin("+",v1401,"if "),R.call(P["join"],v1392," and "))," then"))
for v1403 in R.iter(v1393) do
if true then
local v1404 = v1403

R.call(P["push_back"],v1378,R.bin("+",v1402,v1404))
end end
local v1405 = R.list()
v1390 = R.assign(v1390,R.num("0"))
while R.bin("<",v1390,v1388) do
local v1406 = R.call(v903,R.get(v1383,v1390))
R.call(P["push_back"],v1405,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1390)),", "),v1406),")"))
v1390 = R.assign(v1390,R.bin("+",v1390,R.num("1")))
end
local v1407 = v1388
while R.bin("<",v1407,v1385) do
local v1408 = R.call(v902,R.get(v1383,v1407))
if R.bin("!=",R.get(v1408,R.num("0")),"pvar") then
R.call(v352["fail"],"default parameter must be a simple name")
end
local v1409 = R.get(v1408,R.num("1"))
local v1410 = R.call(v891,R.get(R.get(v1384,v1407),R.num("0")),v1382)
R.call(P["push_back"],v1378,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1402,"local v_"),R.call(v869,v1409))," = "),v1410))
R.call(P["push_back"],v1405,R.bin("+","v_",R.call(v869,v1409)))
v1407 = R.assign(v1407,R.bin("+",v1407,R.num("1")))
end
local v1411 = R.bin("+","R.call(",v1379)
if R.bin(">",R.call(P["len"],v1405),R.num("0")) then
v1411 = R.assign(v1411,R.bin("+",R.bin("+",v1411,", "),R.call(P["join"],v1405,", ")))
end
v1411 = R.assign(v1411,R.bin("+",v1411,")"))
R.call(P["push_back"],v1378,R.bin("+",R.bin("+",R.bin("+",v1402,"do return "),v1411)," end"))
R.call(P["push_back"],v1378,R.bin("+",v1401,"end"))
R.call(P["push_back"],v1378,R.bin("+",v1400,"end"))
v1388 = R.assign(v1388,R.bin("+",v1388,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_wrappers") end)
v857["cg_wrappers"] = v907
v908 = R.fn("collect_aliases",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1412 = R.patternArg(A,K,0,"stmts")

do
local v1413 = R.list()
for v1414 in R.iter(v1412) do
if true then
local v1415 = v1414

if R.bin("==",R.get(v1415,R.num("0")),"typedef") then
R.call(P["push_back"],v1413,R.list(R.get(v1415,R.num("1")),R.get(v1415,R.num("2")),R.call(v723["normalize_type_tokens"],R.get(v1415,R.num("3")))))
end
end end
do return v1413 end

end
return R.None
end end
error("no matching clause for collect_aliases") end)
v857["collect_aliases"] = v908
v909 = R.fn("clause_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","clause"},false,false) then
local v1416 = R.patternArg(A,K,0,"ctx")
local v1417 = R.patternArg(A,K,1,"clause")

do
local v1418 = R.list()
for v1419 in R.iter(R.get(v1417,R.num("0"))) do
if true then
local v1420 = v1419

R.call(v864,v1420,v1418)
end end
for v1421 in R.iter(R.get(v1417,R.num("1"))) do
if true then
local v1422 = v1421

if R.bin(">",R.call(P["len"],v1422),R.num("0")) then
R.call(v865,R.get(v1422,R.num("0")),v1418)
end
end end
R.call(v866,R.get(v1417,R.num("3")),v1418)
local v1423 = R.call(v876,v1416,v1418)
if R.bin(">",R.call(P["len"],v1417),R.num("5")) then
R.set(v1423,R.num("7"),R.get(v1417,R.num("5")))
else
R.set(v1423,R.num("7"),R.list())
end
if R.bin(">",R.call(P["len"],v1417),R.num("4")) then
R.set(v1423,R.num("8"),R.get(v1417,R.num("4")))
else
R.set(v1423,R.num("8"),R.list())
end
do return v1423 end

end
return R.None
end end
error("no matching clause for clause_ctx") end)
v857["clause_ctx"] = v909
v910 = R.fn("resolve_use_segments",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"segments","ctx"},false,false) then
local v1424 = R.patternArg(A,K,0,"segments")
local v1425 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1424),R.num("0")) then
do return R["None"] end
end
local v1426 = R.get(R.get(v1424,R.num("0")),R.num("1"))
local v1427 = ""
if R.bin("==",v1426,"FunTools") then
v1427 = R.assign(v1427,"R[\"FunTools\"]")
else
v1427 = R.assign(v1427,R.call(v871,v1425,v1426))
if R.bin("==",v1427,"") then
R.call(v352["fail"],R.bin("+","unknown module ",v1426))
end
end
if (R.bin("==",R.call(P["len"],v1424),R.num("1")) and R.bin("!=",v1426,"FunTools")) then
do return R["None"] end
end
local v1428 = R.num("1")
while R.bin("<",v1428,R.call(P["len"],v1424)) do
local v1429 = R.get(v1424,v1428)
local v1430 = R.get(v1429,R.num("0"))
if R.bin("==",v1430,"name") then
if R.bin("==",v1428,R.bin("-",R.call(P["len"],v1424),R.num("1"))) then
R.call(v872,v1425,R.get(v1429,R.num("1")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1427),", "),R.call(v881,R.get(v1429,R.num("1")))),")"))
else
v1427 = R.assign(v1427,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1427),", "),R.call(v881,R.get(v1429,R.num("1")))),")"))
end
elseif R.bin("==",v1430,"group") then
for v1431 in R.iter(R.get(v1429,R.num("1"))) do
if true then
local v1432 = v1431

R.call(v872,v1425,v1432,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1427),", "),R.call(v881,v1432)),")"))
end end
elseif R.bin("==",v1430,"all") then
R.call(v352["fail"],R.bin("+","use ... is not supported for module ",v1426))
end
v1428 = R.assign(v1428,R.bin("+",v1428,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_use_segments") end)
v857["resolve_use_segments"] = v910
v911 = R.fn("cg_module_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","table_var","body","level","ctx"},false,false) then
local v1433 = R.patternArg(A,K,0,"lines")
local v1434 = R.patternArg(A,K,1,"table_var")
local v1435 = R.patternArg(A,K,2,"body")
local v1436 = R.patternArg(A,K,3,"level")
local v1437 = R.patternArg(A,K,4,"ctx")

do
local v1438 = R.call(v887,v1436)
local v1439 = R.list()
for v1440 in R.iter(v1435) do
if true then
local v1441 = v1440

if R.bin("==",R.get(v1441,R.num("0")),"fun") then
local v1442 = R.call(v875,v1437,"fn")
R.call(v872,v1437,R.get(v1441,R.num("1")),v1442)
R.call(P["push_back"],v1439,R.bin("+","local ",v1442))
elseif R.bin("==",R.get(v1441,R.num("0")),"mod") then
local v1443 = R.call(v875,v1437,"mod")
R.call(v872,v1437,R.get(v1441,R.num("1")),v1443)
R.call(v874,v1437,R.get(v1441,R.num("1")),v1443)
R.call(P["push_back"],v1439,R.bin("+","local ",v1443))
end
end end
local v1444 = R.call(v867,R.call(v868,v1437,R.num("9")))
for v1445 in R.iter(R.call(v908,v1435)) do
if true then
local v1446 = v1445

R.call(P["push_back"],v1444,v1446)
end end
R.set(v1437,R.num("9"),v1444)
for v1447 in R.iter(v1435) do
if true then
local v1448 = v1447

if R.bin("==",R.get(v1448,R.num("0")),"use") then
R.call(v910,R.get(v1448,R.num("1")),v1437)
end
end end
for v1449 in R.iter(v1439) do
if true then
local v1450 = v1449

R.call(P["push_back"],v1433,R.bin("+",v1438,v1450))
end end
for v1451 in R.iter(v1435) do
if true then
local v1452 = v1451

local v1453 = R.get(v1452,R.num("0"))
if R.bin("==",v1453,"fun") then
local v1454 = R.call(v871,v1437,R.get(v1452,R.num("1")))
R.call(v912,v1433,v1452,v1454,v1437)
if (not R.call(v870,R.get(v1452,R.num("1")))) then
R.call(P["push_back"],v1433,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1438,v1434),"["),R.call(v881,R.get(v1452,R.num("1")))),"] = "),v1454))
end
elseif R.bin("==",v1453,"mod") then
R.call(v896,v1433,v1452,v1436,v1437)
local v1455 = R.call(v871,v1437,R.get(v1452,R.num("1")))
if (not R.call(v870,R.get(v1452,R.num("1")))) then
R.call(P["push_back"],v1433,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1438,v1434),"["),R.call(v881,R.get(v1452,R.num("1")))),"] = "),v1455))
end
elseif (R.bin("==",v1453,"use") or R.bin("==",v1453,"typedef")) then
do local unused = R["None"] end
elseif (R.bin("==",v1453,"decl") or R.bin("==",v1453,"decl_typed")) then
R.call(v896,v1433,v1452,v1436,v1437)
if (not R.call(v870,R.get(v1452,R.num("1")))) then
R.call(P["push_back"],v1433,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1438,v1434),"["),R.call(v881,R.get(v1452,R.num("1")))),"] = v_"),R.call(v869,R.get(v1452,R.num("1")))))
end
elseif R.bin("==",v1453,"assign") then
R.call(v896,v1433,v1452,v1436,v1437)
if (R.bin("==",R.get(R.get(v1452,R.num("1")),R.num("0")),"var") and (not R.call(v870,R.get(R.get(v1452,R.num("1")),R.num("1"))))) then
R.call(P["push_back"],v1433,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1438,v1434),"["),R.call(v881,R.get(R.get(v1452,R.num("1")),R.num("1")))),"] = v_"),R.call(v869,R.get(R.get(v1452,R.num("1")),R.num("1")))))
end
else
R.call(v896,v1433,v1452,v1436,v1437)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_module_body") end)
v857["cg_module_body"] = v911
v912 = R.fn("cg_fun_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","target","ctx"},false,false) then
local v1456 = R.patternArg(A,K,0,"lines")
local v1457 = R.patternArg(A,K,1,"node")
local v1458 = R.patternArg(A,K,2,"target")
local v1459 = R.patternArg(A,K,3,"ctx")

do
local v1460 = R.get(v1457,R.num("1"))
local v1461 = R.get(v1457,R.num("2"))
local v1462 = v1458
R.call(P["push_back"],v1456,R.bin("+",R.bin("+",R.bin("+",v1462," = R.fn("),R.call(v881,v1460)),", function(...) local A,K=R.args(...)"))
for v1463 in R.iter(v1461) do
if true then
local v1464 = v1463

local v1465 = R.call(v909,v1459,v1464)
R.call(v906,v1456,v1464,R.num("1"),v1465)
end end
for v1466 in R.iter(v1461) do
if true then
local v1467 = v1466

local v1468 = R.call(v909,v1459,v1467)
R.call(v907,v1456,v1462,v1467,R.num("1"),v1468)
end end
R.call(P["push_back"],v1456,R.bin("+",R.bin("+","    error(",R.call(v881,R.bin("+","no matching clause for ",v1460))),")"))
R.call(P["push_back"],v1456,"end)")
if (R.bin(">",R.call(P["len"],v1457),R.num("4")) and R.bin("!=",R.get(v1457,R.num("4")),"")) then
R.call(P["push_back"],v1456,R.bin("+",R.bin("+",v1458,"[R.atom(\"doc\")] = "),R.call(v881,R.get(v1457,R.num("4")))))
end
if R.bin(">",R.call(P["len"],v1457),R.num("3")) then
local v1469 = R.get(v1457,R.num("3"))
local v1470 = R.bin("-",R.call(P["len"],v1469),R.num("1"))
while R.bin(">=",v1470,R.num("0")) do
R.call(P["push_back"],v1456,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1458," = R.call("),R.call(v891,R.get(v1469,v1470),v1459)),", "),v1458),")"))
v1470 = R.assign(v1470,R.bin("-",v1470,R.num("1")))
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun_target") end)
v857["cg_fun_target"] = v912
v913 = R.fn("cg_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","prefix","ctx"},false,false) then
local v1471 = R.patternArg(A,K,0,"lines")
local v1472 = R.patternArg(A,K,1,"node")
local v1473 = R.patternArg(A,K,2,"prefix")
local v1474 = R.patternArg(A,K,3,"ctx")

do
R.call(v912,v1471,v1472,R.bin("+",v1473,R.get(v1472,R.num("1"))),v1474)
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun") end)
v857["cg_fun"] = v913
v914 = R.fn("gen_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","ctx"},false,false) then
local v1475 = R.patternArg(A,K,0,"stmts")
local v1476 = R.patternArg(A,K,1,"ctx")

do
R.set(v1476,R.num("0"),R.list())
for v1477 in R.iter(v1475) do
if true then
local v1478 = v1477

if R.bin("==",R.get(v1478,R.num("0")),"fun") then
R.call(P["push_back"],R.get(v1476,R.num("0")),R.get(v1478,R.num("1")))
end
end end
R.set(v1476,R.num("4"),R.list())
R.set(v1476,R.num("5"),R.list())
R.set(v1476,R.num("7"),R.list())
R.set(v1476,R.num("8"),R.list())
R.set(v1476,R.num("9"),R.list())
local v1479 = R.list()
local v1480 = R.list()
for v1481 in R.iter(R.get(v1476,R.num("3"))) do
if true then
local v1482 = v1481

R.call(P["push_back"],v1480,R.list("mod",R.get(v1482,R.num("0")),R.get(v1482,R.num("1"))))
local v1483 = R.call(v875,v1476,"mod")
R.call(v874,v1476,R.get(v1482,R.num("0")),v1483)
R.call(v872,v1476,R.get(v1482,R.num("0")),v1483)
R.call(P["push_back"],v1479,R.bin("+","local ",v1483))
end end
for v1484 in R.iter(v1480) do
if true then
local v1485 = v1484

R.call(v896,v1479,v1485,R.num("0"),v1476)
end end
local v1486 = R.list()
for v1487 in R.iter(v1475) do
if true then
local v1488 = v1487

if (R.bin("==",R.get(v1488,R.num("0")),"decl") or R.bin("==",R.get(v1488,R.num("0")),"decl_typed")) then
R.call(v863,v1486,R.get(v1488,R.num("1")))
elseif R.bin("==",R.get(v1488,R.num("0")),"destructure") then
R.call(v864,R.get(v1488,R.num("1")),v1486)
end
end end
for v1489 in R.iter(v1486) do
if true then
local v1490 = v1489

R.call(P["push_back"],v1479,R.bin("+","local v_",R.call(v869,v1490)))
end end
for v1491 in R.iter(v1475) do
if true then
local v1492 = v1491

if (R.bin("==",R.get(v1492,R.num("0")),"mod") and R.bin("==",R.call(v873,v1476,R.get(v1492,R.num("1"))),"")) then
local v1493 = R.call(v875,v1476,"mod")
R.call(v874,v1476,R.get(v1492,R.num("1")),v1493)
R.call(v872,v1476,R.get(v1492,R.num("1")),v1493)
R.call(P["push_back"],v1479,R.bin("+","local ",v1493))
end
end end
R.set(v1476,R.num("9"),R.call(v908,v1475))
R.set(v1476,R.num("5"),R.list())
R.call(v866,v1475,R.get(v1476,R.num("5")))
for v1494 in R.iter(v1486) do
if true then
local v1495 = v1494

R.call(v863,R.get(v1476,R.num("5")),v1495)
end end
for v1496 in R.iter(v1475) do
if true then
local v1497 = v1496

if R.bin("==",R.get(v1497,R.num("0")),"use") then
R.call(v910,R.get(v1497,R.num("1")),v1476)
end
end end
for v1498 in R.iter(v1475) do
if true then
local v1499 = v1498

if R.bin("==",R.get(v1499,R.num("0")),"fun") then
R.call(v913,v1479,v1499,"simp_",v1476)
elseif R.bin("==",R.get(v1499,R.num("0")),"op") then
R.call(v912,v1479,v1499,R.bin("+",R.bin("+","R.ops[",R.call(v881,R.get(v1499,R.num("1")))),"]"),v1476)
else
R.call(v896,v1479,v1499,R.num("0"),v1476)
end
end end
do return R.call(P["join"],v1479,"\n") end

end
return R.None
end end
error("no matching clause for gen_program") end)
v857["gen_program"] = v914
end
local v1500 = {__module=true}
do
local v1501
v1501 = R.fn("runtime_bundle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","local R = {}\ndo\nlocal unpack = table.unpack or unpack\nlocal function pack(...) return {n = select('#', ...), ...} end\nlocal atoms = {}\nfunction R.atom(name)\n    if not atoms[name] then atoms[name] = {kind='Atom', name=name} end\n    return atoms[name]\nend\nfunction R.list(...) return {kind='List', ...} end\nfunction R.tuple(...) return {kind='Tuple', ...} end\nR.None = {kind='None', tag=true}\nfunction R.tag(name, ...)\n    if name == 'None' and select('#', ...) == 0 then return R.None end\n    return {kind=name, tag=true, ...}\nend\nfunction R.Ok(...) return R.tag('Ok', ...) end\nfunction R.Err(...) return R.tag('Err', ...) end\nfunction R.Some(...) return R.tag('Some', ...) end\n\n-- Numeric hooks are installed by the next chunk, not at runtime initialization.\nlocal function numeric(v) return R.numeric and R.numeric(v) or type(v)=='number' end\nlocal function less(a,b)\n    if R.compare and numeric(a) and numeric(b) then return R.compare(a,b)<0 end\n    return a<b\nend\nlocal function add(a,b)\n    if R.arith and numeric(a) and numeric(b) then return R.arith('+',a,b) end\n    return a+b\nend\nlocal function key(k)\n    if numeric(k) then return 'n' .. (R.numberKey and R.numberKey(k) or tostring(k)) end\n    if type(k)=='string' then return 's' .. k end\n    return k\nend\nlocal function index(i)\n    if type(i) ~= 'number' and numeric(i) then i = tonumber(R.numberKey(i)) end\n    assert(type(i)=='number' and i >= 0 and i % 1 == 0, 'expected nonnegative integer index')\n    return i\nend\n-- Keep index arithmetic separate: clx otherwise evaluates it for nonnumeric map keys.\nfunction R.offset(k) return index(k)+1 end\nfunction R.map(name, flat)\n    if type(name) ~= 'string' then return R.transform(name, flat) end\n    local m = {kind=name=='' and 'Map' or name, entries={}, order={}}\n    assert(#flat % 2 == 0, 'expected key/value pairs')\n    for i=1,#flat,2 do R.set(m, flat[i], flat[i+1]) end\n    return m\nend\nfunction R.get(o, k)\n    if type(o)=='string' then\n        local i = R.offset(k)\n        if i <= #o then return o:sub(i,i) end\n        return nil\n    end\n    if o.entries then\n        local e = o.entries[key(k)]\n        if e then return e.value end\n        return nil\n    end\n    if numeric(k) then return o[R.offset(k)] end\n    return o[k]\nend\nfunction R.set(o, k, v)\n    assert(v ~= nil, 'use None instead of nil')\n    if o.entries then\n        local id = key(k)\n        local e = o.entries[id]\n        if not e then\n            e = {key=k}\n            o.entries[id], o.order[#o.order+1] = e, e\n        end\n        e.value = v\n    else\n        local i = R.offset(k)\n        assert(o.kind=='List' and i <= #o, 'invalid list assignment')\n        o[i] = v\n    end\n    return v\nend\nfunction R.len(o) return type(o)=='table' and o.order and #o.order or #o end\nR.size = R.len\nfunction R.empty(o) return R.len(o)==0 end\nfunction R.is(o, kind, n)\n    return type(o)=='table' and o.kind==kind and (n==nil or R.len(o)==n)\nend\nlocal function equal(a,b,seen)\n    if rawequal(a,b) then return true end\n    if numeric(a) or numeric(b) then return numeric(a) and numeric(b) and key(a)==key(b) end\n    if type(a)~='table' or type(b)~='table' or not a.kind or a.kind~=b.kind then return false end\n    if a.tag~=b.tag or (not a.entries)~=(not b.entries) then return false end\n    if not (a.entries or a.tag or a.kind=='List' or a.kind=='Tuple') then return false end\n    if R.len(a)~=R.len(b) then return false end\n    if seen[a] and seen[a][b] then return true end\n    seen[a] = seen[a] or {}\n    seen[a][b] = true\n    if a.entries then\n        for id,e in pairs(a.entries) do\n            if not b.entries[id] or not equal(e.value,b.entries[id].value,seen) then return false end\n        end\n    else\n        for i=1,#a do if not equal(a[i],b[i],seen) then return false end end\n    end\n    return true\nend\nfunction R.eq(a,b) return equal(a,b,{}) end\nlocal function render(v,active)\n    if numeric(v) then return R.numberKey(v) end\n    if type(v)~='table' or not v.kind then return tostring(v) end\n    if active[v] then return '...' end\n    active[v] = true\n    local parts, left, right = {}, '(', ')'\n    if v.entries then\n        left, right = (v.kind=='Map' and '' or v.kind)..'{', '}'\n        for i,e in ipairs(v.order) do parts[i]=render(e.key,active)..': '..render(e.value,active) end\n    else\n        if v.tag then\n            left = v.kind..'('\n            if #v==0 then left,right=v.kind,'' end\n        elseif v.kind=='List' then left,right='[',']'\n        elseif v.kind=='Atom' then left,right='@'..v.name,''\n        elseif v.kind~='Tuple' then left,right='<'..v.kind..'>','' end\n        for i=1,#v do parts[i]=render(v[i],active) end\n    end\n    active[v]=nil\n    return left..table.concat(parts,', ')..right\nend\nfunction R.str(v) return render(v,{}) end\nfunction R.print(...)\n    local out = {}\n    for i=1,select('#',...) do out[i]=R.str(select(i,...)) end\n    print(table.concat(out,' '))\nend\n\nlocal tasks,current={},nil\nfunction R.generator(fn)\n    -- Capture a stable frame, not a parameter slot reused by clx on suspension.\n    local state={fn=fn}\n    local co = coroutine.create(function() state.fn(coroutine.yield) end)\n    return {kind='Generator', nextValue=function()\n        if coroutine.status(co)=='dead' then return nil end\n        while true do\n            local ok,v = coroutine.resume(co)\n            if not ok then error(v,0) end\n            if coroutine.status(co)=='dead' then return nil end\n            if not (current and current.wait) then return v end\n            -- Forward scheduler suspension through nested generator frames.\n            coroutine.yield()\n        end\n    end}\nend\nfunction R.iter(o)\n    if type(o)=='function' then return o end\n    if type(o)=='string' then return o:gmatch('.') end\n    if o.nextValue then return o.nextValue end\n    local i=0\n    return function()\n        i=i+1\n        if o.entries then\n            local e=o.order[i]\n            if e then return R.tuple(e.key,e.value) end\n            return nil\n        end\n        return o[i]\n    end\nend\nfunction R.enumerate(o,start)\n    return R.generator(function(emit)\n        local i=start or 0\n        for x in R.iter(o) do emit(R.tuple(i,x)); i=i+1 end\n    end)\nend\nfunction R.range(first,last,step)\n    if last==nil then first,last=0,first end\n    step=step or 1\n    assert(not R.eq(step,0),'zero range step')\n    return R.generator(function(emit)\n        local i, up=first,less(0,step)\n        while (up and less(i,last)) or (not up and less(last,i)) do\n            emit(i)\n            i=add(i,step)\n        end\n    end)\nend\nfunction R.collect(o)\n    local a=R.list()\n    for x in R.iter(o) do a[#a+1]=x end\n    return a\nend\nfunction R.transform(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then return R.Some(f(o[1])) end\n    if R.is(o,'Ok',1) then return R.Ok(f(o[1])) end\n    if R.is(o,'Err',1) then return o end\n    local a=R.list()\n    for x in R.iter(o) do R.push_back(a,f(x)) end\n    return a\nend\nfunction R.filter(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then if f(o[1]) then return o end return R.None end\n    local a=R.list()\n    for x in R.iter(o) do if f(x) then a[#a+1]=x end end\n    return a\nend\nfunction R.reduce(o,f,init)\n    local acc=init\n    for x in R.iter(o) do\n        if acc==nil then acc=x else acc=f(acc,x) end\n    end\n    return acc\nend\nfunction R.fold(o,init,f) return R.reduce(o,f,init) end\nfunction R.for_each(o,f) for x in R.iter(o) do f(x) end end\nR.foreach=R.for_each\nfunction R.any(o,f) for x in R.iter(o) do if f(x) then return true end end return false end\nfunction R.all(o,f) for x in R.iter(o) do if not f(x) then return false end end return true end\nfunction R.sum(o) return R.reduce(o,add,0) end\nfunction R.zip(a,b)\n    if a==R.None or R.is(a,'Some',1) or b==R.None or R.is(b,'Some',1) then\n        if R.is(a,'Some',1) and R.is(b,'Some',1) then return R.Some(R.tuple(a[1],b[1])) end\n        return R.None\n    end\n    local nextB=R.iter(b)\n    local out=R.list()\n    for x in R.iter(a) do\n        local y=nextB()\n        if y==nil then break end\n        out[#out+1]=R.tuple(x,y)\n    end\n    return out\nend\nfunction R.keys(m) return R.transform(m,function(p) return p[1] end) end\nfunction R.values(m) return R.transform(m,function(p) return p[2] end) end\n\n-- Vector capacity is a logical high-water mark; Lua manages physical storage.\nlocal function bound(a,i)\n    i=index(i)\n    assert(i<=#a,'index out of bounds')\n    return i\nend\nfunction R.at(a,i)\n    local v=R.get(a,i)\n    assert(v~=nil,'index out of bounds')\n    return v\nend\nfunction R.front(a) return R.at(a,0) end\nfunction R.back(a) return R.at(a,#a-1) end\nfunction R.capacity(a) return math.max(#a,a.cap or 0) end\nfunction R.reserve(a,n) a.cap=math.max(R.capacity(a),index(n)); return a end\nfunction R.shrink_to_fit(a) a.cap=#a; return a end\nfunction R.insert(a,i,v)\n    assert(v~=nil,'cannot insert nil')\n    table.insert(a,bound(a,i)+1,v)\n    return a\nend\nfunction R.push_back(a,v) return R.insert(a,#a,v) end\nfunction R.push_front(a,v) return R.insert(a,0,v) end\nR.push,R.append,R.emplace_back=R.push_back,R.push_back,R.push_back\nfunction R.remove(a,i)\n    R.reserve(a,#a)\n    R.at(a,i)\n    return table.remove(a,index(i)+1)\nend\nfunction R.pop_back(a) return R.remove(a,#a-1) end\nfunction R.pop_front(a) return R.remove(a,0) end\nR.pop=R.pop_back\nfunction R.erase(a,i,j)\n    if a.entries then\n        local id=key(i)\n        for p,e in ipairs(a.order) do\n            if e==a.entries[id] then table.remove(a.order,p); a.entries[id]=nil; break end\n        end\n        return a\n    end\n    i=bound(a,i)\n    j=bound(a,j or i+1)\n    assert(j>=i,'reversed erase range')\n    R.reserve(a,#a)\n    for p=i+1,#a do a[p]=a[p+j-i] end\n    return a\nend\nfunction R.clear(a)\n    if a.entries then a.entries,a.order={},{}; return a end\n    return R.erase(a,0,#a)\nend\nfunction R.resize(a,n,v)\n    n=index(n)\n    if n<#a then return R.erase(a,n,#a) end\n    if v==nil then v=R.None end\n    for i=#a+1,n do a[i]=v end\n    return a\nend\nfunction R.extend(a,b)\n    if a==b then b=R.collect(b) end\n    for x in R.iter(b) do a[#a+1]=x end\n    return a\nend\nfunction R.assign(a,b,v)\n    if a==b then return a end\n    R.clear(a)\n    if numeric(b) then return R.resize(a,b,v) end\n    return R.extend(a,b)\nend\nfunction R.slice(a,i,j)\n    if type(a)=='string' then\n        local n=#a\n        i=index(i or 0); j=index(j or n)\n        assert(j<=n,'string slice out of bounds')\n        assert(j>=i,'reversed string slice range')\n        return a:sub(i+1,j)\n    end\n    local out=R.list()\n    for p=bound(a,i or 0)+1,bound(a,j or #a) do out[#out+1]=a[p] end\n    return out\nend\nfunction R.swap(a,i,j)\n    if j==nil then\n        local tmp=R.collect(a)\n        R.assign(a,i); R.assign(i,tmp)\n    else\n        local x,y=R.at(a,i),R.at(a,j)\n        R.set(a,i,y); R.set(a,j,x)\n    end\n    return a\nend\nfunction R.reverse(a)\n    for i=1,math.floor(#a/2) do local j=#a-i+1; a[i],a[j]=a[j],a[i] end\n    return a\nend\nfunction R.sort(a,f)\n    if f then table.sort(a,function(x,y) return f(x,y) end) else table.sort(a,less) end\n    return a\nend\nfunction R.sorted(o,f) return R.sort(R.collect(o),f) end\nfunction R.find_if(o,f)\n    local i=0\n    for x in R.iter(o) do if f(x) then return i end; i=i+1 end\n    return -1\nend\nfunction R.find(o,v) return R.find_if(o,function(x) return R.eq(x,v) end) end\nfunction R.contains(o,v)\n    if type(o)=='string' then return type(v)=='string' and o:find(v,1,true)~=nil end\n    if type(o)=='table' and o.entries then return o.entries[key(v)]~=nil end\n    return R.find(o,v)~=-1\nend\nfunction R.count(o,v)\n    local n=0\n    for x in R.iter(o) do if R.eq(x,v) then n=n+1 end end\n    return n\nend\n\n-- FIFO queues with constant-time removal of losing select cases.\nlocal function push(q,node)\n    node.prev,node.owner=q.last,q\n    if q.last then q.last.next=node else q.first=node end\n    q.last=node\nend\nlocal function unlink(node)\n    local q=node.owner\n    if node.prev then node.prev.next=node.next else q.first=node.next end\n    if node.next then node.next.prev=node.prev else q.last=node.prev end\n    node.prev,node.next,node.owner=nil,nil,nil\nend\nlocal function cancel(w)\n    for _,node in ipairs(w) do unlink(node) end\nend\nlocal function register(w,q,i,v)\n    local node={waiter=w,i=i,value=v}\n    w[#w+1]=node\n    push(q,node)\nend\nlocal function wake(node,value,err)\n    local w=node.waiter\n    cancel(w)\n    w.i,w.value,w.err=node.i,value,err\n    if w.task then push(tasks,w.task) end\nend\nlocal function tick()\n    local t=tasks.first\n    unlink(t)\n    current=t\n    local result=pack(coroutine.resume(t.co))\n    current=nil\n    if coroutine.status(t.co)=='dead' then\n        t.result=result\n        while t.joiners.first do wake(t.joiners.first) end\n    elseif not t.wait then push(tasks,t) end\nend\nlocal function park(w)\n    if current then\n        -- Generator frames forward this suspension to the task coroutine.\n        current.wait=w\n        coroutine.yield()\n        current.wait=nil\n    else\n        while not w.i do\n            if not tasks.first then\n                cancel(w)\n                error('cooperative scheduler deadlock')\n            end\n            tick()\n        end\n    end\n    if w.err then error(w.err,0) end\n    return w.i,w.value\nend\nfunction R.spawn(fn,...)\n    local args=pack(...)\n    args.fn=fn\n    local t={kind='Task',joiners={},co=coroutine.create(function() return args.fn(unpack(args,1,args.n)) end)}\n    push(tasks,t)\n    return t\nend\nfunction R.join(t)\n    if not t.result then\n        local w={task=current}\n        register(w,t.joiners,1)\n        park(w)\n    end\n    local r=t.result\n    if not r[1] then error(r[2],0) end\n    return unpack(r,2,r.n)\nend\nfunction R.yield(...)\n    local co,main=coroutine.running()\n    if co and not main then return coroutine.yield(...) end\n    if tasks.first then tick() end\nend\nfunction R.channel(cap)\n    return {kind='Channel',limit=cap and index(cap) or math.huge,head=1,tail=0,queue={},send={},recv={}}\nend\nfunction R.chan(n) return R.channel(n or 0) end\nlocal function buffer(c,v)\n    c.tail=c.tail+1\n    c.queue[c.tail]=v\nend\nlocal function trySend(c,v)\n    assert(not c.closed,'closed channel')\n    if c.recv.first then wake(c.recv.first,v)\n    elseif c.tail-c.head+1<c.limit then buffer(c,v)\n    else return false end\n    return true\nend\nlocal function tryRecv(c)\n    local sender=c.send.first\n    if c.head<=c.tail then\n        local v=c.queue[c.head]\n        c.queue[c.head],c.head=nil,c.head+1\n        -- Reserve the freed slot before another sender can overtake this one.\n        if sender then buffer(c,sender.value); wake(sender) end\n        return true,v\n    end\n    if sender then wake(sender); return true,sender.value end\n    return c.closed,nil\nend\nfunction R.send(c,v)\n    assert(v~=nil,'cannot send nil')\n    if not trySend(c,v) then\n        local w={task=current}\n        register(w,c.send,1,v)\n        park(w)\n    end\nend\nfunction R.recv(c)\n    local ok,v=tryRecv(c)\n    if ok then return v end\n    local w={task=current}\n    register(w,c.recv,1)\n    local _,value=park(w)\n    return value\nend\nR.receive=R.recv\nfunction R.select(cases,hasDefault)\n    for _,case in ipairs(cases) do\n        assert(case[1]=='recv' or case[1]=='send','invalid select operation')\n        assert(case[2].kind=='Channel','expected channel')\n        assert(case[1]~='send' or case[3]~=nil,'cannot send nil')\n    end\n    -- Probe before registering so a select cannot rendezvous with itself.\n    for i,case in ipairs(cases) do\n        if case[1]=='recv' then\n            local ok,v=tryRecv(case[2])\n            if ok then return i,v end\n        elseif trySend(case[2],case[3]) then return i,nil end\n    end\n    if hasDefault then return 0,nil end\n    local w={task=current}\n    for i,case in ipairs(cases) do register(w,case[2][case[1]],i,case[3]) end\n    return park(w)\nend\nfunction R.close(c)\n    c.closed=true\n    while c.recv.first do wake(c.recv.first) end\n    while c.send.first do wake(c.send.first,nil,'closed channel') end\nend\n\nlocal ffi\nlocal function native()\n    if not ffi then\n        local ok,mod=pcall(require,'ffi')\n        assert(ok,'C interop requires LuaJIT ffi')\n        ffi=mod\n    end\n    return ffi\nend\nfunction R.cdef(decl) return native().cdef(decl) end\nfunction R.loadlib(name) return native().load(name) end\nfunction R.cstr(ptr) return native().string(ptr) end\n-- FFI returns 64-bit integers as cdata. Convert them to Simp numbers.\nfunction R.cvalue(v)\n    if type(v)~='cdata' then return v end\n    local s=tostring(v)\n    local digits=s:match('^(-?%d+)LL$') or s:match('^(-?%d+)ULL$')\n    if digits then return R.num(digits) end\n    return v\nend\n-- C takes machine numbers: convert arbitrary-precision values at the boundary.\nlocal function cplain(v)\n    if type(v)=='table' and R.numeric(v) then return tonumber(R.numberKey(v)) end\n    return v\nend\nfunction R.cargs(...)\n    local n=select('#',...)\n    local a={}\n    for i=1,n do a[i]=cplain((select(i,...))) end\n    return unpack(a,1,n)\nend\nlocal common_cdefs_ready=false\nlocal function ensure_common_cdefs()\n    if common_cdefs_ready then return end\n    native().cdef[[\nint abs(int);\nlong labs(long);\ndouble fabs(double);\ndouble sqrt(double);\ndouble pow(double, double);\ndouble floor(double);\ndouble ceil(double);\ndouble exp(double);\ndouble log(double);\ndouble sin(double);\ndouble cos(double);\ndouble tan(double);\nsize_t strlen(const char *);\nint strcmp(const char *, const char *);\nint toupper(int);\nint tolower(int);\n]]\n    common_cdefs_ready=true\nend\nR.C=setmetatable({}, {\n    __index=function(_,name) return function(...) ensure_common_cdefs(); return R.cvalue(native().C[name](R.cargs(...))) end end,\n    __call=function(_,name,...) ensure_common_cdefs(); return R.cvalue(native().C[name](R.cargs(...))) end\n})\nend\n\n-- Embedded after local R = {}. Magnitudes are unsigned decimal strings;\n-- scale counts fractional places. Keep native results short enough that\n-- LuaJIT's default tostring never rounds them or switches to exponent form.\ndo\n    local mt = {}\n    local function trim(s)\n        local i = s:find('[^0]')\n        return i and s:sub(i) or '0'\n    end\n\n    local function pad(s, n)\n        if s == '0' or n == 0 then return s end\n        return s .. string.rep('0', n)\n    end\n\n    local function make(sign, digits, scale)\n        digits = trim(digits)\n        if digits == '0' then return 0 end\n        if scale < 0 then\n            digits, scale = pad(digits, -scale), 0\n        elseif scale > 0 then\n            local last = #digits\n            while scale > 0 and digits:byte(last) == 48 do\n                last, scale = last - 1, scale - 1\n            end\n            digits = digits:sub(1, last)\n        end\n        if scale == 0 and #digits <= 14 then return sign * tonumber(digits) end\n        return setmetatable({sign = sign, digits = digits, scale = scale}, mt)\n    end\n\n    function R.num(s)\n        if type(s) ~= 'string' then error('expected numeric string') end\n        local body, exp = s:match('^([+-]?[%d.]+)[eE]([+-]?%d+)$')\n        local prefix, whole, frac = (body or s):match('^([+-]?)(%d*)%.?(%d*)$')\n        if not prefix or whole .. frac == '' then error('invalid number: ' .. s) end\n        exp = tonumber(exp or '0')\n        if exp < -1000000 or exp > 1000000 then error('decimal exponent out of range') end\n        return make(prefix == '-' and -1 or 1, whole .. frac, #frac - exp)\n    end\n\n    function R.numeric(v)\n        if type(v) == 'number' then return v > -math.huge and v < math.huge end\n        return type(v) == 'table' and getmetatable(v) == mt\n    end\n\n    local function parts(v)\n        if not R.numeric(v) then error('expected finite number') end\n        if type(v) == 'table' then return v.sign, v.digits, v.scale end\n        if v == 0 then return 1, '0', 0 end\n        if v % 1 ~= 0 then return parts(R.num(tostring(v))) end\n        local s = math.type and math.type(v) == 'integer' and tostring(v) or string.format('%.0f', v)\n        if v < 0 then return -1, s:sub(2), 0 end\n        return 1, s, 0\n    end\n\n    function R.numberKey(v)\n        local sign, d, k = parts(v)\n        if k >= #d then\n            d = '0.' .. string.rep('0', k - #d) .. d\n        elseif k > 0 then\n            d = d:sub(1, #d-k) .. '.' .. d:sub(#d-k+1)\n        end\n        return (sign < 0 and '-' or '') .. d\n    end\n\n    local function cmp(a, b)\n        if #a ~= #b then return #a < #b and -1 or 1 end\n        if a == b then return 0 end\n        return a < b and -1 or 1\n    end\n\n    local function align(a, i, b, j)\n        local k = math.max(i, j)\n        return pad(a, k-i), pad(b, k-j), k\n    end\n\n    function R.compare(x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if s ~= t then return s end\n        return s * cmp(align(a, i, b, j))\n    end\n\n    function R.neg(x)\n        local s, a, i = parts(x)\n        return make(-s, a, i)\n    end\n\n    -- Compute a + direction*b, with a >= b for subtraction.\n    local function combine(a, b, direction)\n        local out, carry = {}, 0\n        local n = math.max(#a, #b)\n        for p = 0, n-1 do\n            local x = p < #a and a:byte(#a-p)-48 or 0\n            local y = p < #b and b:byte(#b-p)-48 or 0\n            local z = x + direction*y + carry\n            out[n-p+1] = string.char(48 + z%10)\n            carry = math.floor(z/10)\n        end\n        out[1] = carry == 1 and '1' or ''\n        return trim(table.concat(out))\n    end\n\n    -- Base 10^6 keeps each multiply-accumulate below 2^53 on LuaJIT.\n    local function chunks(d)\n        local v = {}\n        for i = #d, 1, -6 do v[#v+1] = tonumber(d:sub(math.max(1, i-5), i)) end\n        return v\n    end\n\n    local function mul(a, b)\n        if a == '0' or b == '0' then return '0' end\n        local x, y, out = chunks(a), chunks(b), {}\n        for i = 1, #x do\n            local carry = 0\n            for j = 1, #y do\n                local p = i+j-1\n                local z = x[i]*y[j] + (out[p] or 0) + carry\n                out[p], carry = z%1000000, math.floor(z/1000000)\n            end\n            out[i+#y] = carry\n        end\n        local text = {}\n        for i = #out, 1, -1 do text[#text+1] = string.format('%06d', out[i]) end\n        return trim(table.concat(text))\n    end\n\n    local function divide(a, b, fractional)\n        if b == '0' then error('division by zero') end\n        local multiples = {[0] = '0', b}\n        for n = 2, 9 do multiples[n] = combine(multiples[n-1], b, 1) end\n        local rem, out = '0', {}\n        local function step(d)\n            rem = trim(rem .. d)\n            local n = 9\n            while cmp(rem, multiples[n]) < 0 do n = n-1 end\n            if n > 0 then rem = combine(rem, multiples[n], -1) end\n            out[#out+1] = string.char(48+n)\n        end\n        for p = 1, #a do step(a:sub(p,p)) end\n        local q = trim(table.concat(out))\n        if not fractional or rem == '0' then return q, rem, 0 end\n\n        -- A terminating reduced denominator divides 10^k for k <= log2(b).\n        -- Continue far enough to distinguish it from a repeating quotient.\n        local limit = math.max(4*#b, #b+34)\n        out = {}\n        while rem ~= '0' and #out < limit do step('0') end\n        local frac = table.concat(out)\n        if rem ~= '0' then\n            if #q > 34 then return pad(q:sub(1,34), #q-34), rem, 0 end\n            local places = q == '0' and frac:find('[^0]')+33 or 34-#q\n            frac = frac:sub(1, places)\n        end\n        return q .. frac, rem, #frac\n    end\n\n    local function power(x, sign, exponent, scale)\n        if scale ~= 0 then error('expected integer exponent') end\n        if exponent == '0' then return 1 end\n        if R.compare(x, 0) == 0 then\n            if sign < 0 then error('division by zero') end\n            return 0\n        end\n        if R.compare(x, 1) == 0 then return 1 end\n        if R.compare(x, -1) == 0 then return exponent:byte(-1)%2 == 0 and 1 or -1 end\n        local n = tonumber(exponent)\n        if n > 9007199254740991 then error('power exponent out of range') end\n        local result = 1\n        while n > 0 do\n            if n%2 == 1 then result = R.arith('*', result, x) end\n            n = math.floor(n/2)\n            if n > 0 then x = R.arith('*', x, x) end\n        end\n        if sign < 0 then return R.arith('/', 1, result) end\n        return result\n    end\n\n    function R.arith(op, x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if op == '*' then return make(s*t, mul(a,b), i+j) end\n        if op == '^' or op == '**' then return power(x, t, b, j) end\n        local k\n        a, b, k = align(a, i, b, j)\n        if op == '+' or op == '-' then\n            if op == '-' then t = -t end\n            if s == t then return make(s, combine(a,b,1), k) end\n            if cmp(a,b) < 0 then return make(t, combine(b,a,-1), k) end\n            return make(s, combine(a,b,-1), k)\n        end\n        if op == '/' or op == '//' or op == '%' then\n            local q, r, places = divide(a, b, op == '/')\n            if op == '/' then return make(s*t, q, places) end\n            if s ~= t and r ~= '0' then\n                q, r = combine(q,'1',1), combine(b,r,-1)\n            end\n            if op == '%' then return make(t, r, k) end\n            return make(s*t, q, 0)\n        end\n        error('unknown arithmetic operator: ' .. tostring(op))\n    end\n\n    function R.abs(x)\n        if R.compare(x,0) < 0 then return R.neg(x) end\n        return x\n    end\n    function R.min(x,y)\n        if R.compare(x,y) <= 0 then return x end\n        return y\n    end\n    function R.max(x,y)\n        if R.compare(x,y) >= 0 then return x end\n        return y\n    end\n    function R.clamp(x,lo,hi)\n        assert(R.compare(lo,hi) <= 0,'clamp bounds reversed')\n        if R.compare(x,lo) < 0 then return lo end\n        if R.compare(x,hi) > 0 then return hi end\n        return x\n    end\n    function R.floor(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s < 0 and -1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s < 0 and frac:find('[^0]') then return R.arith('-',v,1) end\n        return v\n    end\n    function R.ceil(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s > 0 and 1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s > 0 and frac:find('[^0]') then return R.arith('+',v,1) end\n        return v\n    end\n    function R.round(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        local whole = #a > k and a:sub(1,#a-k) or '0'\n        local frac = #a > k and a:sub(#a-k+1) or string.rep('0',k-#a)..a\n        local v = make(1,whole,0)\n        if frac:byte(1) >= 53 then v = R.arith('+',v,1) end\n        if s < 0 then return R.neg(v) end\n        return v\n    end\n    function R.gcd(a,b)\n        local _,_,ka = parts(a); local _,_,kb = parts(b)\n        assert(ka == 0 and kb == 0,'gcd expects integers')\n        local x,y = R.abs(a),R.abs(b)\n        while R.compare(y,0) ~= 0 do\n            local r = R.arith('%',x,y)\n            x,y = y,R.abs(r)\n        end\n        return x\n    end\n    function R.divmod(a,b)\n        return R.tuple(R.arith('//',a,b), R.arith('%',a,b))\n    end\n    function R.sqrt(x)\n        if R.compare(x,0) < 0 then error('sqrt of negative number') end\n        if R.compare(x,0) == 0 then return 0 end\n        local approx = tonumber(R.numberKey(x))\n        if not approx or approx == math.huge then error('number out of range for sqrt') end\n        local y = R.num(string.format('%.17g',math.sqrt(approx)))\n        for _=1,8 do y = R.arith('/',R.arith('+',y,R.arith('/',x,y)),2) end\n        return y\n    end\n    function R.pow(x,y) return R.arith('^',x,y) end\n    function R.parse_int(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?%d+$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.parse_decimal(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?[%d%.]+[eE]?[+-]?%d*$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.random() return math.random() end\n    function R.random_int(lo,hi)\n        local a,b = tonumber(R.numberKey(lo)),tonumber(R.numberKey(hi))\n        assert(a and b and a <= b,'invalid random range')\n        return math.random(a,b)\n    end\n    function R.random_seed(seed)\n        math.randomseed(tonumber(R.numberKey(seed)))\n        return R.None\n    end\n\n    mt.__tostring, mt.__unm = R.numberKey, R.neg\n    mt.__eq = function(a,b) return R.compare(a,b) == 0 end\n    mt.__lt = function(a,b) return R.compare(a,b) < 0 end\n    mt.__le = function(a,b) return R.compare(a,b) <= 0 end\n    for name, op in pairs({__add='+', __sub='-', __mul='*', __div='/', __idiv='//', __mod='%', __pow='^'}) do\n        mt[name] = function(a,b) return R.arith(op,a,b) end\n    end\nend\n\ndo\nlocal unpack = table.unpack or unpack\nlocal spread, kw, named = {}, {}, {}\nfunction R.spread(list) return setmetatable({list}, spread) end\nfunction R.kw(map) return setmetatable({map}, kw) end\nfunction R.named(name,value) return setmetatable({name,value}, named) end\n\nfunction R.args(...)\n    local a,k = R.list(), R.map('',{})\n    local function keyword(name,value)\n        assert(type(name)=='string', 'expected string keyword')\n        assert(R.get(k,name)==nil, 'duplicate keyword: '..name)\n        R.set(k,name,value)\n    end\n    for i=1,select('#',...) do\n        local v = select(i,...)\n        local marker = getmetatable(v)\n        if marker==spread then\n            assert(R.is(v[1],'List') or R.is(v[1],'Tuple'), 'expected list to spread')\n            for _,x in ipairs(v[1]) do a[#a+1]=x end\n        elseif marker==kw then\n            assert(type(v[1])=='table' and v[1].entries, 'expected keyword map')\n            for _,e in ipairs(v[1].order) do keyword(e.key,e.value) end\n        elseif marker==named then\n            keyword(v[1],v[2])\n        else\n            assert(v~=nil, 'use None instead of nil')\n            a[#a+1]=v\n        end\n    end\n    return a,k\nend\n\n-- Keep keywords marked so forwarding through a vararg wrapper is lossless.\nfunction R.call(fn,...)\n    for i=1,select('#',...) do\n        local marker = getmetatable((select(i,...)))\n        if marker==spread or marker==kw or marker==named then\n            local a,k = R.args(...)\n            if #k.order>0 then a[#a+1]=R.kw(k) end\n            return fn(unpack(a))\n        end\n    end\n    return fn(...)\nend\n\nlocal callable = {__call=function(self,...) return R.call(self.fn,...) end}\nlocal nameKey,docKey,wrappedKey = R.atom('name'),R.atom('doc'),R.atom('wrapped')\nfunction R.fn(name,fn,doc)\n    return setmetatable({kind='Fn',fn=R.catch(fn),[nameKey]=name,[docKey]=doc or R.None,[wrappedKey]=R.None}, callable)\nend\nR.FunTools = {__module=true}\nfunction R.FunTools.wraps(original)\n    return function(wrapper)\n        if type(wrapper)=='function' then wrapper=R.fn(original[nameKey],wrapper) end\n        wrapper[nameKey],wrapper[docKey],wrapper[wrappedKey] = original[nameKey],original[docKey],original\n        return wrapper\n    end\nend\nfunction R.field(v,name)\n    if v.__module then\n        assert(v[name]~=nil,'unknown field: '..name)\n        return v[name]\n    end\n    return R.get(v,R.atom(name))\nend\nfunction R.dot(receiver,name,fallback,...)\n    if receiver==R.C then return R.call(R.C[name],...) end\n    if type(receiver)=='table' and receiver.__module then\n        assert(name:sub(1,1)~='_', 'private module field: '..name)\n        local field = R.get(receiver,name)\n        assert(field~=nil, 'unknown module field: '..name)\n        return R.call(field,...)\n    end\n    if type(receiver)=='table' and (receiver.entries or receiver.kind=='Fn') then\n        local field=R.get(receiver,R.atom(name))\n        if field~=nil then return R.call(field,...) end\n    end\n    return R.call(fallback,receiver,...)\nend\n\nlocal function kind(v)\n    if R.numeric(v) then return 'Num' end\n    local t = type(v)\n    if t=='table' then return rawget(v,'kind') or t end\n    if t=='string' then return 'Str' end\n    if t=='boolean' then return 'Bool' end\n    if t=='function' then return 'Fn' end\n    return t\nend\n\n-- Split only outside nested generic arguments.\nlocal function split(s,sep)\n    local parts,start,depth = {},1,0\n    for i=1,#s do\n        local c=s:sub(i,i)\n        if c=='[' or c=='<' or c=='{' then depth=depth+1\n        elseif c==']' or c=='>' or c=='}' then depth=depth-1\n        elseif depth==0 and c==sep then\n            parts[#parts+1]=s:sub(start,i-1)\n            start=i+1\n        end\n    end\n    parts[#parts+1]=s:sub(start)\n    return parts\nend\nlocal function isChar(v)\n    return type(v)=='string' and v:match('^[%z\\1-\\127\\194-\\244][\\128-\\191]*$')~=nil\nend\nlocal function dynamicType(v)\n    local t=kind(v)\n    if t=='Num' then return R.numberKey(v):find('%.') and 'Decimal' or 'Int' end\n    if t=='Str' and isChar(v) then return 'Char' end\n    return t\nend\nlocal function matches(v,s,G)\n    local union=split(s,'|')\n    if #union>1 then\n        -- Only commit bindings from a successful alternative.\n        for _,alt in ipairs(union) do\n            local trial=setmetatable({}, {__index=G})\n            if matches(v,alt,trial) then\n                for name,t in pairs(trial) do G[name]=t end\n                return true\n            end\n        end\n        return false\n    end\n    local record,keys=s:match('^([%w_]+)%%{(.*)}$')\n    if record then\n        if kind(v)~=record or type(v)~='table' or not v.entries then return false end\n        local required,extras={},{}\n        for k in keys:gmatch('[^,]+') do\n            local prefix=k:sub(1,1)\n            if prefix==\"'\" then extras[#extras+1]=k\n            else\n                local key\n                if prefix=='@' then key=R.atom(k:sub(2))\n                else key=k:sub(2):gsub('..',function(pair) return string.char(tonumber(pair,16)) end) end\n                if R.get(v,key)==nil then return false end\n                required[key]=true\n            end\n        end\n        if #extras==0 then return true end\n        local function accepts(extra,t)\n            local g=G[extra]\n            if g==nil then return true end\n            if type(g)=='string' then return g==t end\n            if type(g)=='table' then return g[t]==true end\n            return false\n        end\n        local function repr(key)\n            if type(key)=='string' then return 's'..key end\n            if R.numeric(key) then return 'n'..R.numberKey(key) end\n            if type(key)=='table' and key.kind=='Atom' then return 'a'..key.name end\n            return type(key)..R.str(key)\n        end\n        local available={}\n        for _,e in ipairs(v.order) do\n            if not required[e.key] then\n                available[#available+1]={key=e.key,type=dynamicType(e.key)}\n            end\n        end\n        table.sort(available,function(a,b)\n            if a.type~=b.type then return a.type<b.type end\n            return repr(a.key)<repr(b.key)\n        end)\n        local assignment,used,results={},{},{}\n        local found=false\n        local function search(pos)\n            if pos>#extras then\n                found=true\n                for i,extra in ipairs(extras) do\n                    local set=results[extra]\n                    if not set then set={}; results[extra]=set end\n                    set[assignment[i]]=true\n                end\n                return\n            end\n            local extra=extras[pos]\n            for idx,cand in ipairs(available) do\n                if not used[idx] and accepts(extra,cand.type) then\n                    used[idx]=true\n                    assignment[pos]=cand.type\n                    search(pos+1)\n                    used[idx]=false\n                    assignment[pos]=nil\n                end\n            end\n        end\n        search(1)\n        if not found then return false end\n        for extra,set in pairs(results) do G[extra]=set end\n        return true\n    end\n    local base,args=s:match('^([%w_]+)%[(.*)%]$')\n    if not base then base,args=s:match('^([%w_]+)<(.*)>$') end\n    if not base then base,args=s:match(\"^([%w_]+)('[%w_]+)$\") end\n    base=base or s\n    if base=='Any' then return true end\n    if base:sub(1,1)==\"'\" then\n        local t=dynamicType(v)\n        if type(G[base])=='table' then\n            if not G[base][t] then return false end\n            G[base]=t\n            return true\n        end\n        if G[base] then return G[base]==t end\n        G[base]=t\n        return true\n    end\n    if base=='Option' then return v==R.None or (R.is(v,'Some',1) and (not args or matches(v[1],args,G))) end\n    if base=='Result' then return R.is(v,'Ok',1) or R.is(v,'Err',1) end\n    if base=='Decimal' then return R.numeric(v) end\n    if base=='Char' then return isChar(v) end\n    if base=='Number' then return R.numeric(v) end\n    if base=='Int' then return R.numeric(v) and not R.numberKey(v):find('%.') end\n    if kind(v)~=base then return false end\n    if not args then return true end\n    local types=split(args,',')\n    if base=='List' then\n        if #types~=1 then return false end\n        for _,x in ipairs(v) do if not matches(x,types[1],G) then return false end end\n    elseif base=='Map' then\n        if #types~=2 then return false end\n        for _,e in ipairs(v.order) do\n            if not matches(e.key,types[1],G) or not matches(e.value,types[2],G) then return false end\n        end\n    elseif base=='Tuple' then\n        if #types~=#v then return false end\n        for i,t in ipairs(types) do if not matches(v[i],t,G) then return false end end\n    end\n    return true\nend\nfunction R.typed(value,s,G,label)\n    assert(matches(value,(s:gsub('%s+','')),G or {}), 'expected '..(label or s)..', got '..kind(value))\n    return value\nend\nR.listAssign = R.assign\nfunction R.assign(old,new)\n    assert(kind(old)==kind(new), 'cannot assign '..kind(new)..' to '..kind(old))\n    return new\nend\n\nR.ops = {}\nlocal active = setmetatable({}, {__mode='k'})\nfunction R.bin(op,a,b)\n    local fn=R.ops[op]\n    if fn then\n        -- Re-entering the same operator from its overload uses the built-in.\n        local thread=coroutine.running() or R\n        local busy=active[thread] or {}\n        if not busy[op] then\n            active[thread],busy[op]=busy,true\n            local ok,result=pcall(R.call,fn,a,b)\n            busy[op]=nil\n            if not ok then error(result,0) end\n            return result\n        end\n    end\n    if op=='in' then return R.contains(b,a) end\n        if op=='is' then return rawequal(a,b) end\n        if op=='==' then return R.eq(a,b) end\n    if op=='!=' or op=='~=' then return not R.eq(a,b) end\n    local cmp\n    if R.numeric(a) and R.numeric(b) then\n        if op~='<' and op~='>' and op~='<=' and op~='>=' then return R.arith(op,a,b) end\n        cmp=R.compare(a,b)\n    elseif type(a)=='string' and type(b)=='string' then\n        if op=='+' or op=='..' then return a..b end\n        if op=='/' then\n            if a=='' then return b end\n            return (a:gsub('/+$',''))..'/'..(b:gsub('^/+',''))\n        end\n        cmp=a==b and 0 or (a<b and -1 or 1)\n    end\n    if cmp then\n        if op=='<' then return cmp<0 end\n        if op=='>' then return cmp>0 end\n        if op=='<=' then return cmp<=0 end\n        if op=='>=' then return cmp>=0 end\n    end\n    error('unsupported operator: '..kind(a)..' '..op..' '..kind(b))\nend\n\n-- ",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"?"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," raises an unwind marker that R.catch turns into an early return from\n-- the innermost R.fn call. This keeps ? usable inside short-circuit\n-- expressions, arguments, closures and if-expressions.\nlocal unwind = {}\nfunction R.propagate(v)\n    if R.is(v,'Err') or v==R.None then\n        error({[unwind]=true,value=v},0)\n    end\n    assert(R.is(v,'Ok',1) or R.is(v,'Some',1),'expected Result or Option')\n    return v[1]\nend\nfunction R.catch(fn)\n    return function(...)\n        local ok,value=pcall(fn,...)\n        if ok then return value end\n        if type(value)=='table' and value[unwind] then return value.value end\n        error(value,0)\n    end\nend\nend\n\n-- Higher-level pure Lua standard library used by the implicit Prelude.\ndo\nlocal task_join = R.join\nlocal function kind(v) return type(v)=='table' and v.kind or nil end\nlocal function is_some(v) return R.is(v,'Some',1) end\nlocal function is_ok(v) return R.is(v,'Ok',1) end\nlocal function is_err(v) return R.is(v,'Err',1) end\nlocal function present(v) return is_some(v) or is_ok(v) end\nlocal function message(v)\n    if type(v)=='string' then return v end\n    return R.str(v)\nend\nlocal function order(a,b)\n    if R.numeric(a) and R.numeric(b) then return R.compare(a,b) end\n    if a < b then return -1 end\n    if a > b then return 1 end\n    return 0\nend\nlocal function utf8chars(s)\n    local out = {}\n    local i,n = 1,#s\n    while i <= n do\n        local b = s:byte(i)\n        local width = 1\n        if b >= 240 then width = 4 elseif b >= 224 then width = 3 elseif b >= 192 then width = 2 end\n        if i + width - 1 > n then width = 1 end\n        out[#out+1] = s:sub(i,i+width-1)\n        i = i + width\n    end\n    return out\nend\n\n-- ---- strings ----\nfunction R.split(text, separator)\n    assert(type(text)=='string' and type(separator)=='string','split expects strings')\n    local out = R.list()\n    if separator == '' then\n        out = utf8chars(text)\n        return out\n    end\n    local pos = 1\n    while true do\n        local first,last = text:find(separator,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        pos = last + 1\n    end\n    return out\nend\nfunction R.join(items, separator)\n    if separator == nil then return task_join(items) end\n    assert(type(separator)=='string','join separator must be a string')\n    local parts = {}\n    local i = 0\n    for value in R.iter(items) do\n        i = i + 1\n        parts[i] = type(value)=='string' and value or R.str(value)\n    end\n    return table.concat(parts,separator)\nend\nfunction R.lower(text)\n    assert(type(text)=='string','lower expects a string')\n    return string.lower(text)\nend\nfunction R.upper(text)\n    assert(type(text)=='string','upper expects a string')\n    return string.upper(text)\nend\nfunction R.trim(text)\n    assert(type(text)=='string','trim expects a string')\n    return (text:gsub('^%s+',''):gsub('%s+$',''))\nend\nfunction R.trim_start(text)\n    assert(type(text)=='string','trim_start expects a string')\n    return (text:gsub('^%s+',''))\nend\nfunction R.trim_end(text)\n    assert(type(text)=='string','trim_end expects a string')\n    return (text:gsub('%s+$',''))\nend\nfunction R.starts_with(text,prefix)\n    assert(type(text)=='string' and type(prefix)=='string','starts_with expects strings')\n    return text:sub(1,#prefix) == prefix\nend\nfunction R.ends_with(text,suffix)\n    assert(type(text)=='string' and type(suffix)=='string','ends_with expects strings')\n    return suffix == '' or text:sub(#text-#suffix+1) == suffix\nend\nfunction R.replace(text,old,new)\n    assert(type(text)=='string' and type(old)=='string' and type(new)=='string','replace expects strings')\n    if old == '' then return text end\n    local out,pos = {},1\n    while true do\n        local first,last = text:find(old,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        out[#out+1] = new\n        pos = last + 1\n    end\n    return table.concat(out)\nend\nfunction R.utf8_len(text)\n    assert(type(text)=='string','utf8_len expects a string')\n    return #utf8chars(text)\nend\nfunction R.utf8_chars(text)\n    assert(type(text)=='string','utf8_chars expects a string')\n    local out = R.list()\n    for _,ch in ipairs(utf8chars(text)) do out[#out+1] = ch end\n    return out\nend\nfunction R.utf8_slice(text,first,last)\n    assert(type(text)=='string','utf8_slice expects a string')\n    local chars = utf8chars(text)\n    local i = first and tonumber(R.numberKey(first)) or 0\n    local j = last and tonumber(R.numberKey(last)) or #chars\n    assert(i >= 0 and j >= i and j <= #chars,'utf8_slice out of bounds')\n    local out = {}\n    for p=i+1,j do out[#out+1] = chars[p] end\n    return table.concat(out)\nend\n\n-- ---- Option and Result ----\nfunction R.is_some(v) return is_some(v) end\nfunction R.is_none(v) return v == R.None end\nfunction R.is_ok(v) return is_ok(v) end\nfunction R.is_err(v) return is_err(v) end\nfunction R.ok(v)\n    if is_ok(v) then return R.Some(v[1]) end\n    if is_err(v) then return R.None end\n    if v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.err(v)\n    if is_err(v) then return R.Some(v[1]) end\n    if is_ok(v) then return R.None end\n    error('expected Result')\nend\nfunction R.unwrap(v)\n    if present(v) then return v[1] end\n    if v == R.None then error('called unwrap on None') end\n    if is_err(v) then error('called unwrap on Err: '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.unwrap_err(v)\n    if is_err(v) then return v[1] end\n    if is_ok(v) then error('called unwrap_err on Ok: '..R.str(v[1])) end\n    error('expected Result')\nend\nfunction R.expect(v,text)\n    if present(v) then return v[1] end\n    local msg = message(text)\n    if v == R.None then error(msg..': None') end\n    if is_err(v) then error(msg..': '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.expect_err(v,text)\n    if is_err(v) then return v[1] end\n    local msg = message(text)\n    if is_ok(v) then error(msg..': Ok('..R.str(v[1])..')') end\n    error('expected Result')\nend\nfunction R.unwrap_or(v,fallback)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.unwrap_or_else(v,fn)\n    if present(v) then return v[1] end\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.map_err(v,fn)\n    if is_err(v) then return R.Err(fn(v[1])) end\n    if is_ok(v) or v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.and_then(v,fn)\n    if v == R.None or is_err(v) then return v end\n    if present(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.or_else(v,fn)\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    if present(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.option_or(v,fallback)\n    if present(v) then return v end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.ok_or(v,err)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(err) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.ok_or_else(v,fn)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(fn()) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.is_some_and(v,predicate)\n    if not is_some(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.is_ok_and(v,predicate)\n    if not is_ok(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.inspect(v,fn)\n    if present(v) then fn(v[1]) end\n    return v\nend\nfunction R.map_or(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.map_or_else(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None then return fallback() end\n    if is_err(v) then return fallback(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.flatten(v)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return v end\n    error('expected Option or Result')\nend\n\n-- ---- collections ----\nfunction R.flat_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        for nested in R.iter(fn(value)) do out[#out+1] = nested end\n    end\n    return out\nend\nfunction R.filter_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        local mapped = fn(value)\n        if is_some(mapped) then out[#out+1] = mapped[1] end\n    end\n    return out\nend\nfunction R.partition(items,predicate)\n    local yes,no = R.list(),R.list()\n    for value in R.iter(items) do\n        if predicate(value) then yes[#yes+1] = value else no[#no+1] = value end\n    end\n    return R.tuple(yes,no)\nend\nfunction R.group_by(items,keyfn)\n    local out = R.map('',{})\n    for value in R.iter(items) do\n        local key = keyfn(value)\n        local bucket = R.get(out,key)\n        if bucket == nil then bucket = R.list(); R.set(out,key,bucket) end\n        bucket[#bucket+1] = value\n    end\n    return out\nend\nfunction R.unique(items)\n    local out = R.list()\n    for value in R.iter(items) do\n        local exists = false\n        for _,seen in ipairs(out) do if R.eq(seen,value) then exists = true; break end end\n        if not exists then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.take(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'take count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then break end\n        out[#out+1] = value; i = i + 1\n    end\n    return out\nend\nfunction R.skip(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'skip count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then out[#out+1] = value end\n        i = i + 1\n    end\n    return out\nend\nfunction R.take_while(items,predicate)\n    local out = R.list()\n    for value in R.iter(items) do\n        if not predicate(value) then break end\n        out[#out+1] = value\n    end\n    return out\nend\nfunction R.skip_while(items,predicate)\n    local out, keeping = R.list(),false\n    for value in R.iter(items) do\n        if not keeping and not predicate(value) then keeping = true end\n        if keeping then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.min_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) < 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.max_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) > 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.sort_by(items,keyfn)\n    local out = R.collect(items)\n    local keyed = {}\n    for i,value in ipairs(out) do keyed[i] = {value=value, key=keyfn(value), index=i} end\n    table.sort(keyed,function(a,b)\n        local c = order(a.key,b.key)\n        if c ~= 0 then return c < 0 end\n        return a.index < b.index\n    end)\n    for i,item in ipairs(keyed) do out[i] = item.value end\n    return out\nend\nfunction R.index_of(items,value) return R.find(items,value) end\nfunction R.sum_by(items,fn)\n    local sum = 0\n    for value in R.iter(items) do sum = R.arith('+',sum,fn(value)) end\n    return sum\nend\n\n-- ---- maps ----\nfunction R.entries(m)\n    assert(type(m)=='table' and m.entries,'entries expects a Map')\n    local out = R.list()\n    for tuple in R.iter(m) do out[#out+1] = tuple end\n    return out\nend\nfunction R.has_key(m,key)\n    assert(type(m)=='table' and m.entries,'has_key expects a Map')\n    return R.get(m,key) ~= nil\nend\nfunction R.get_or(m,key,fallback)\n    local value = R.get(m,key)\n    if value == nil then return fallback end\n    return value\nend\nfunction R.merge(a,b)\n    assert(type(a)=='table' and a.entries and type(b)=='table' and b.entries,'merge expects Maps')\n    local name = a.kind == 'Map' and '' or a.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(a.order) do R.set(out,e.key,e.value) end\n    for _,e in ipairs(b.order) do R.set(out,e.key,e.value) end\n    return out\nend\nfunction R.map_values(m,fn)\n    assert(type(m)=='table' and m.entries,'map_values expects a Map')\n    local name = m.kind == 'Map' and '' or m.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(m.order) do R.set(out,e.key,fn(e.value)) end\n    return out\nend\nfunction R.put(m,key,value)\n    assert(type(m)=='table' and m.entries,'put expects a Map')\n    R.set(m,key,value)\n    return m\nend\nfunction R.update(m,key,fn)\n    assert(type(m)=='table' and m.entries,'update expects a Map')\n    local current = R.get(m,key)\n    if current == nil then return m end\n    R.set(m,key,fn(current))\n    return m\nend\n\n-- ---- files, environment and paths ----\nlocal function io_available() return type(io)=='table' and io.open ~= nil end\nfunction R.cli_args()\n    local out = R.list()\n    if type(arg) ~= 'table' then return out end\n    local n = 0\n    for k in pairs(arg) do if type(k)=='number' and k > n then n = k end end\n    for i=1,n do out[#out+1] = tostring(arg[i]) end\n    return out\nend\nfunction R.env(name)\n    assert(type(name)=='string','env expects a variable name')\n    local ok,value = pcall(function() return os.getenv(name) end)\n    if not ok or value == nil then return R.None end\n    return R.Some(value)\nend\nfunction R.read_file(path)\n    assert(type(path)=='string','read_file expects a path')\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'rb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local data = f:read('*a')\n    f:close()\n    if data == nil then return R.Err('cannot read file') end\n    return R.Ok(data)\nend\nfunction R.write_file(path,data)\n    assert(type(path)=='string','write_file expects a path')\n    if type(data) ~= 'string' then data = R.str(data) end\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'wb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local ok,writeErr = f:write(data)\n    f:close()\n    if not ok then return R.Err(writeErr or 'cannot write file') end\n    return R.Ok(true)\nend\nfunction R.read_stdin()\n    if type(io) ~= 'table' or io.read == nil then return R.Err('io library unavailable') end\n    local data = io.read('*a')\n    if data == nil then return R.Err('cannot read stdin') end\n    return R.Ok(data)\nend\nfunction R.exit(code)\n    local n = code and tonumber(R.numberKey(code)) or 0\n    if os and os.exit then os.exit(n) end\n    return R.None\nend\nfunction R.path_join(a,b)\n    assert(type(a)=='string' and type(b)=='string','path_join expects strings')\n    if b:sub(1,1) == '/' or a == '' then return b end\n    if b == '' then return a end\n    if a:sub(-1) == '/' then return a..b end\n    return a..'/'..b\nend\nfunction R.path_dirname(path)\n    assert(type(path)=='string','path_dirname expects a string')\n    local trimmed = path:gsub('/+$','')\n    local i = trimmed:match('^.*()/')\n    if not i then return '.' end\n    if i == 1 then return '/' end\n    return trimmed:sub(1,i-1)\nend\nfunction R.path_basename(path)\n    assert(type(path)=='string','path_basename expects a string')\n    local trimmed = path:gsub('/+$','')\n    return trimmed:match('([^/]*)$') or ''\nend\nfunction R.path_ext(path)\n    assert(type(path)=='string','path_ext expects a string')\n    local base = path:match('([^/]*)$') or ''\n    local dot = base:match('()%.')\n    while dot do\n        local nextDot = base:match('()%.',dot+1)\n        if not nextDot then break end\n        dot = nextDot\n    end\n    if not dot or dot == 1 then return '' end\n    return base:sub(dot)\nend\nlocal function shell_quote(s)\n    return \"'\" .. tostring(s):gsub(\"'\", \"'\\\\''\") .. \"'\"\nend\nlocal function shell_ok(cmd)\n    local ok = os.execute(cmd)\n    return ok == true or ok == 0\nend\nfunction R.cwd()\n    local ok, value = pcall(function() return os.getenv('PWD') end)\n    if ok and type(value) == 'string' and value ~= '' then return value end\n    return '.'\nend\nfunction R.path_exists(path)\n    assert(type(path)=='string','path_exists expects a string')\n    local f = io.open(path,'rb')\n    if f then f:close(); return true end\n    return shell_ok('test -e ' .. shell_quote(path))\nend\nfunction R.make_dir(path)\n    assert(type(path)=='string','make_dir expects a string')\n    if path == '' then return false end\n    return shell_ok('mkdir -p -- ' .. shell_quote(path))\nend\nfunction R.remove_tree(path)\n    assert(type(path)=='string','remove_tree expects a string')\n    if path == '' or path == '/' then return false end\n    return shell_ok('rm -rf -- ' .. shell_quote(path))\nend\nfunction R.list_dir(path)\n    assert(type(path)=='string','list_dir expects a string')\n    local out = R.list()\n    local p = io.popen('find ' .. shell_quote(path) .. \" -mindepth 1 -maxdepth 1 -printf '%f\\\\n' 2>/dev/null\")\n    if not p then return out end\n    local names = {}\n    for line in p:lines() do names[#names+1] = line end\n    p:close()\n    table.sort(names)\n    for i=1,#names do out[i] = names[i] end\n    return out\nend\nfunction R.copy_file(src,dst)\n    assert(type(src)=='string' and type(dst)=='string','copy_file expects paths')\n    local input = io.open(src,'rb')\n    if not input then return R.Err('cannot open ' .. src) end\n    local data = input:read('*a')\n    input:close()\n    return R.write_file(dst, data)\nend\nend\n\n\ndo\nlocal unpack = table.unpack or unpack\nlocal function wrap(lib,name)\n    return function(...)\n        local fn=assert(lib and lib[name], 'Lua library function unavailable: '..name)\n        local args = {...}\n        for i=1,#args do\n            local v=args[i]\n            if type(v)=='table' and R.numeric(v) then\n                args[i]=tonumber(R.numberKey(v))\n            end\n        end\n        local result = fn(unpack(args))\n        if result == nil then return R.None end\n        return result\n    end\nend\nR.Lua = {__module=true}\nR.Lua.string={__module=true}\nR.Lua.string.len=wrap(string,\"len\")\nR.Lua.string.lower=wrap(string,\"lower\")\nR.Lua.string.upper=wrap(string,\"upper\")\nR.Lua.string.reverse=wrap(string,\"reverse\")\nR.Lua.string.sub=wrap(string,\"sub\")\nR.Lua.string.rep=wrap(string,\"rep\")\nR.Lua.string.char=wrap(string,\"char\")\nR.Lua.string.format=wrap(string,\"format\")\nR.Lua.string.find=wrap(string,\"find\")\nR.Lua.string.match=wrap(string,\"match\")\nR.Lua.string.gmatch=wrap(string,\"gmatch\")\nR.Lua.string.gsub=wrap(string,\"gsub\")\nR.Lua.string.byte=wrap(string,\"byte\")\nR.Lua.math={__module=true}\nR.Lua.math.abs=wrap(math,\"abs\")\nR.Lua.math.ceil=wrap(math,\"ceil\")\nR.Lua.math.floor=wrap(math,\"floor\")\nR.Lua.math.sqrt=wrap(math,\"sqrt\")\nR.Lua.math.exp=wrap(math,\"exp\")\nR.Lua.math.log=wrap(math,\"log\")\nR.Lua.math.sin=wrap(math,\"sin\")\nR.Lua.math.cos=wrap(math,\"cos\")\nR.Lua.math.tan=wrap(math,\"tan\")\nR.Lua.math.rad=wrap(math,\"rad\")\nR.Lua.math.deg=wrap(math,\"deg\")\nR.Lua.math.min=wrap(math,\"min\")\nR.Lua.math.max=wrap(math,\"max\")\nR.Lua.math.fmod=wrap(math,\"fmod\")\nR.Lua.math.modf=function(x) local a,c=math.modf(tonumber(R.numberKey(x)) or x); return R.tuple(a,c) end\nR.Lua.math.random=wrap(math,\"random\")\nR.Lua.math.randomseed=wrap(math,\"randomseed\")\nR.Lua.table={__module=true}\nR.Lua.table.concat=wrap(table,\"concat\")\nR.Lua.table.insert=wrap(table,\"insert\")\nR.Lua.table.remove=wrap(table,\"remove\")\nR.Lua.table.sort=wrap(table,\"sort\")\nR.Lua.table.pack=wrap(table,\"pack\")\nR.Lua.os={__module=true}\nR.Lua.os.clock=wrap(os,\"clock\")\nR.Lua.os.time=wrap(os,\"time\")\nR.Lua.os.date=wrap(os,\"date\")\nend\n\n\ndo\n-- R.typed asserts on mismatch and can return false on success.\nfunction R.patternTyped(v,t,G)\n    local ok = pcall(R.typed,v,t,G)\n    return ok\nend\nfunction R.patternShape(v,tag)\n    return not v.entries and (v.tag==true)==tag\nend\nfunction R.patternMap(v,name)\n    return type(v)=='table' and v.entries~=nil and (name=='' or R.is(v,name))\nend\nfunction R.patternList(v,n)\n    return R.is(v,'List') and R.len(v)>=n\nend\nfunction R.patternPrefix(v,p)\n    return type(v)=='string' and v:sub(1,#p)==p\nend\nfunction R.patternAfter(v,p)\n    return v:sub(#p+1)\nend\nfunction R.patternArgs(a,k,names,rest,kw)\n    if not rest and #a>#names then return false end\n    local used={}\n    local count=0\n    for i,name in ipairs(names) do\n        if i<=#a then\n            if name and R.get(k,name)~=nil then return false end\n        else\n            if not name or used[name] or R.get(k,name)==nil then return false end\n            used[name]=true\n            count=count+1\n        end\n    end\n    return kw or count==R.len(k)\nend\nfunction R.patternArg(a,k,i,name)\n    if i<#a then return R.get(a,i) end\n    return R.get(k,name)\nend\nfunction R.patternRest(a,n)\n    local t=R.list()\n    for i=n+1,#a do t[#t+1]=a[i] end\n    return t\nend\nfunction R.patternKeys(k,names)\n    local used,t={},R.map('',{})\n    for _,name in ipairs(names) do if name then used[name]=true end end\n    for _,e in ipairs(k.order) do\n        if not used[e.key] then R.set(t,e.key,e.value) end\n    end\n    return t\nend\nend\n\nlocal P = {}\nP[\"filter\"] = R.fn(\"filter\",assert(R[\"filter\"]),\"Keep the elements for which predicate returns true. Returns a new list in encounter order and leaves the input unchanged.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2, 3].filter(|n|{n > 1})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 3]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"map\"] = R.fn(\"map\",assert(R[\"transform\"]),\"Apply transform to each element and return the results in a new list.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2].map(|n|{n * 2})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 4]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"transform\"] = R.fn(\"transform\",assert(R[\"transform\"]),\"Apply a function to each element and collect the results in order.\")\nP[\"size\"] = R.fn(\"size\",assert(R[\"size\"]),\"Count the elements in a collection, entries in a map, or bytes in a string.\")\nP[\"len\"] = R.fn(\"len\",assert(R[\"len\"]),\"Return the number of elements, map entries, or string bytes.\")\nP[\"empty\"] = R.fn(\"empty\",assert(R[\"empty\"]),\"Return true if the collection has no elements.\")\nP[\"all\"] = R.fn(\"all\",assert(R[\"all\"]),\"Return true if every element satisfies predicate. An empty input returns true.\")\nP[\"any\"] = R.fn(\"any\",assert(R[\"any\"]),\"Return true as soon as an element satisfies predicate. An empty input returns false.\")\nP[\"for_each\"] = R.fn(\"for_each\",assert(R[\"for_each\"]),\"Call action once for each element in iteration order.\")\nP[\"sum\"] = R.fn(\"sum\",assert(R[\"sum\"]),\"Add all elements, starting from zero.\")\nP[\"reduce\"] = R.fn(\"reduce\",assert(R[\"reduce\"]),\"Combine elements from left to right. Without an initial value the first element becomes the accumulator.\")\nP[\"fold\"] = R.fn(\"fold\",assert(R[\"fold\"]),\"Start with initial and call combine(accumulator, element) for each element.\")\nP[\"collect\"] = R.fn(\"collect\",assert(R[\"collect\"]),\"Copy an iterable into a new list, consuming an iterator if supplied.\")\nP[\"enumerate\"] = R.fn(\"enumerate\",assert(R[\"enumerate\"]),\"Yield (index, element) pairs. The first index defaults to zero.\")\nP[\"range\"] = R.fn(\"range\",assert(R[\"range\"]),\"Yield numbers up to but excluding stop. Start defaults to zero and step to one. The step must be nonzero.\")\nP[\"zip\"] = R.fn(\"zip\",assert(R[\"zip\"]),\"Pair corresponding elements in order, stopping at the shorter input.\")\nP[\"keys\"] = R.fn(\"keys\",assert(R[\"keys\"]),\"Return the keys in insertion order.\")\nP[\"values\"] = R.fn(\"values\",assert(R[\"values\"]),\"Return the values in key insertion order.\")\nP[\"at\"] = R.fn(\"at\",assert(R[\"at\"]),\"Return the element at a zero-based index. An invalid index raises an error.\")\nP[\"front\"] = R.fn(\"front\",assert(R[\"front\"]),\"Return the first element. An empty list raises an error.\")\nP[\"back\"] = R.fn(\"back\",assert(R[\"back\"]),\"Return the last element. An empty list raises an error.\")\nP[\"capacity\"] = R.fn(\"capacity\",assert(R[\"capacity\"]),\"Return the logical capacity, which is at least the current size.\")\nP[\"reserve\"] = R.fn(\"reserve\",assert(R[\"reserve\"]),\"Raise the logical capacity to at least count without changing the size.\")\nP[\"shrink_to_fit\"] = R.fn(\"shrink_to_fit\",assert(R[\"shrink_to_fit\"]),\"Set the logical capacity to the current size and return the same list.\")\nP[\"insert\"] = R.fn(\"insert\",assert(R[\"insert\"]),\"Insert value before the zero-based index and return the modified list.\")\nP[\"push_back\"] = R.fn(\"push_back\",assert(R[\"push_back\"]),\"Append value in place and return the same list.\")\nP[\"push_front\"] = R.fn(\"push_front\",assert(R[\"push_front\"]),\"Insert value at the beginning and return the modified list.\")\nP[\"push\"] = R.fn(\"push\",assert(R[\"push_back\"]),\"Append value in place. Alias for push_back.\")\nP[\"append\"] = R.fn(\"append\",assert(R[\"push_back\"]),\"Append one value and return the modified list.\")\nP[\"emplace_back\"] = R.fn(\"emplace_back\",assert(R[\"push_back\"]),\"Append one value in place. Alias for push_back.\")\nP[\"remove\"] = R.fn(\"remove\",assert(R[\"remove\"]),\"Remove and return the element at a zero-based index.\")\nP[\"pop_back\"] = R.fn(\"pop_back\",assert(R[\"pop_back\"]),\"Remove and return the last element. An empty list raises an error.\")\nP[\"pop_front\"] = R.fn(\"pop_front\",assert(R[\"pop_front\"]),\"Remove and return the first element. An empty list raises an error.\")\nP[\"pop\"] = R.fn(\"pop\",assert(R[\"pop_back\"]),\"Remove and return the last element. Alias for pop_back.\")\nP[\"erase\"] = R.fn(\"erase\",assert(R[\"erase\"]),\"Remove a key or index, or erase the half-open interval [start, stop) in place.\")\nP[\"clear\"] = R.fn(\"clear\",assert(R[\"clear\"]),\"Remove all elements or entries and return the same collection.\")\nP[\"resize\"] = R.fn(\"resize\",assert(R[\"resize\"]),\"Change the list size in place. New positions hold fill, defaulting to None.\")\nP[\"extend\"] = R.fn(\"extend\",assert(R[\"extend\"]),\"Append every element of other and return the modified list.\")\nP[\"assign\"] = R.fn(\"assign\",assert(R[\"listAssign\"]),\"Replace the contents with elements from another iterable or count copies of value.\")\nP[\"slice\"] = R.fn(\"slice\",assert(R[\"slice\"]),\"Copy elements from start inclusive to stop exclusive. Omitted bounds default to zero and the list size.\")\nP[\"swap\"] = R.fn(\"swap\",assert(R[\"swap\"]),\"Exchange the contents of two lists or swap two indexed elements in place.\")\nP[\"reverse\"] = R.fn(\"reverse\",assert(R[\"reverse\"]),\"Reverse the list in place and return it.\")\nP[\"sort\"] = R.fn(\"sort\",assert(R[\"sort\"]),\"Sort the list in place. An optional comparator returns true when its first argument belongs before its second.\")\nP[\"sorted\"] = R.fn(\"sorted\",assert(R[\"sorted\"]),\"Return a sorted copy without changing the input. The optional comparator must not block.\")\nP[\"find_if\"] = R.fn(\"find_if\",assert(R[\"find_if\"]),\"Return the zero-based index of the first matching element, or -1 if none matches.\")\nP[\"find\"] = R.fn(\"find\",assert(R[\"find\"]),\"Return the first zero-based index of value, or -1 if absent.\")\nP[\"contains\"] = R.fn(\"contains\",assert(R[\"contains\"]),\"Test whether the collection contains value. For maps this tests key membership.\")\nP[\"count\"] = R.fn(\"count\",assert(R[\"count\"]),\"Count the elements equal to value.\")\nP[\"split\"] = R.fn(\"split\",assert(R[\"split\"]),\"Split text by a literal separator. An empty separator splits into UTF-8 characters.\")\nP[\"join\"] = R.fn(\"join\",assert(R[\"join\"]),\"Join values with a separator. With one task argument, wait for the spawned task.\")\nP[\"lower\"] = R.fn(\"lower\",assert(R[\"lower\"]),\"Convert ASCII letters to lowercase.\")\nP[\"upper\"] = R.fn(\"upper\",assert(R[\"upper\"]),\"Convert ASCII letters to uppercase.\")\nP[\"trim\"] = R.fn(\"trim\",assert(R[\"trim\"]),\"Remove leading and trailing whitespace.\")\nP[\"trim_start\"] = R.fn(\"trim_start\",assert(R[\"trim_start\"]),\"Remove leading whitespace.\")\nP[\"trim_end\"] = R.fn(\"trim_end\",assert(R[\"trim_end\"]),\"Remove trailing whitespace.\")\nP[\"starts_with\"] = R.fn(\"starts_with\",assert(R[\"starts_with\"]),\"Return true when text starts with prefix.\")\nP[\"ends_with\"] = R.fn(\"ends_with\",assert(R[\"ends_with\"]),\"Return true when text ends with suffix.\")\nP[\"replace\"] = R.fn(\"replace\",assert(R[\"replace\"]),\"Replace every plain occurrence of old with new.\")\nP[\"utf8_len\"] = R.fn(\"utf8_len\",assert(R[\"utf8_len\"]),\"Count Unicode code points in text.\")\nP[\"utf8_chars\"] = R.fn(\"utf8_chars\",assert(R[\"utf8_chars\"]),\"Split text into single UTF-8 characters.\")\nP[\"utf8_slice\"] = R.fn(\"utf8_slice\",assert(R[\"utf8_slice\"]),\"Extract a zero-based half-open slice by Unicode code points.\")\nP[\"is_some\"] = R.fn(\"is_some\",assert(R[\"is_some\"]),\"Return true when value is Some.\")\nP[\"is_none\"] = R.fn(\"is_none\",assert(R[\"is_none\"]),\"Return true when value is None.\")\nP[\"is_ok\"] = R.fn(\"is_ok\",assert(R[\"is_ok\"]),\"Return true when value is Ok.\")\nP[\"is_err\"] = R.fn(\"is_err\",assert(R[\"is_err\"]),\"Return true when value is Err.\")\nP[\"ok\"] = R.fn(\"ok\",assert(R[\"ok\"]),\"Convert a Result to Option: Ok(x) becomes Some(x), Err becomes None.\")\nP[\"err\"] = R.fn(\"err\",assert(R[\"err\"]),\"Convert a Result to Option: Err(e) becomes Some(e), Ok becomes None.\")\nP[\"unwrap\"] = R.fn(\"unwrap\",assert(R[\"unwrap\"]),\"Unwrap Ok or Some, raising an error for Err or None.\")\nP[\"unwrap_err\"] = R.fn(\"unwrap_err\",assert(R[\"unwrap_err\"]),\"Unwrap the error of Err, raising an error for Ok.\")\nP[\"expect\"] = R.fn(\"expect\",assert(R[\"expect\"]),\"Unwrap Ok or Some, raising message with the failing value otherwise.\")\nP[\"expect_err\"] = R.fn(\"expect_err\",assert(R[\"expect_err\"]),\"Unwrap Err, raising message with Ok otherwise.\")\nP[\"unwrap_or\"] = R.fn(\"unwrap_or\",assert(R[\"unwrap_or\"]),\"Return the contained value, or fallback for Err and None.\")\nP[\"unwrap_or_else\"] = R.fn(\"unwrap_or_else\",assert(R[\"unwrap_or_else\"]),\"Return the contained value, or call fallback lazily for Err or None.\")\nP[\"map_err\"] = R.fn(\"map_err\",assert(R[\"map_err\"]),\"Transform an Err value, leaving Ok and Option values unchanged.\")\nP[\"and_then\"] = R.fn(\"and_then\",assert(R[\"and_then\"]),\"Chain Option or Result computations without nested matching.\")\nP[\"or_else\"] = R.fn(\"or_else\",assert(R[\"or_else\"]),\"Return the value when present, otherwise call a fallback producing a value.\")\nP[\"or\"] = R.fn(\"or\",assert(R[\"option_or\"]),\"Return the value when present, otherwise return the fallback value.\")\nP[\"ok_or\"] = R.fn(\"ok_or\",assert(R[\"ok_or\"]),\"Convert None to Err(err) and Some(x) to Ok(x).\")\nP[\"ok_or_else\"] = R.fn(\"ok_or_else\",assert(R[\"ok_or_else\"]),\"Convert None to Err(fallback()) and Some(x) to Ok(x).\")\nP[\"is_some_and\"] = R.fn(\"is_some_and\",assert(R[\"is_some_and\"]),\"Return true when Some exists and satisfies predicate.\")\nP[\"is_ok_and\"] = R.fn(\"is_ok_and\",assert(R[\"is_ok_and\"]),\"Return true when Ok exists and satisfies predicate.\")\nP[\"inspect\"] = R.fn(\"inspect\",assert(R[\"inspect\"]),\"Call action on the contained value when present and return the original value.\")\nP[\"map_or\"] = R.fn(\"map_or\",assert(R[\"map_or\"]),\"Map or return a default value when Err or None.\")\nP[\"map_or_else\"] = R.fn(\"map_or_else\",assert(R[\"map_or_else\"]),\"Map or call a lazy default function when Err or None.\")\nP[\"flatten\"] = R.fn(\"flatten\",assert(R[\"flatten\"]),\"Flatten a nested Option or Result by one level.\")\nP[\"flat_map\"] = R.fn(\"flat_map\",assert(R[\"flat_map\"]),\"Map each element to an iterable and concatenate the results.\")\nP[\"filter_map\"] = R.fn(\"filter_map\",assert(R[\"filter_map\"]),\"Map elements and keep only Some results.\")\nP[\"partition\"] = R.fn(\"partition\",assert(R[\"partition\"]),\"Split elements into a tuple of passing and failing lists.\")\nP[\"group_by\"] = R.fn(\"group_by\",assert(R[\"group_by\"]),\"Group elements into a Map keyed by the result of key.\")\nP[\"unique\"] = R.fn(\"unique\",assert(R[\"unique\"]),\"Remove duplicate elements while preserving first occurrence order.\")\nP[\"take\"] = R.fn(\"take\",assert(R[\"take\"]),\"Return at most count elements from the front.\")\nP[\"skip\"] = R.fn(\"skip\",assert(R[\"skip\"]),\"Return elements after skipping the first count.\")\nP[\"take_while\"] = R.fn(\"take_while\",assert(R[\"take_while\"]),\"Take elements while predicate is true.\")\nP[\"skip_while\"] = R.fn(\"skip_while\",assert(R[\"skip_while\"]),\"Skip elements while predicate is true, then keep the rest.\")\nP[\"min_by\"] = R.fn(\"min_by\",assert(R[\"min_by\"]),\"Return Some(element) with the smallest key, or None when empty.\")\nP[\"max_by\"] = R.fn(\"max_by\",assert(R[\"max_by\"]),\"Return Some(element) with the largest key, or None when empty.\")\nP[\"sort_by\"] = R.fn(\"sort_by\",assert(R[\"sort_by\"]),\"Return a copy sorted by the key returned from keyfn.\")\nP[\"index_of\"] = R.fn(\"index_of\",assert(R[\"index_of\"]),\"Return the zero-based index of value, or -1 when absent.\")\nP[\"sum_by\"] = R.fn(\"sum_by\",assert(R[\"sum_by\"]),\"Sum values produced by fn for every element.\")\nP[\"entries\"] = R.fn(\"entries\",assert(R[\"entries\"]),\"Return key-value pairs in insertion order.\")\nP[\"has_key\"] = R.fn(\"has_key\",assert(R[\"has_key\"]),\"Return true when key exists in the map.\")\nP[\"get_or\"] = R.fn(\"get_or\",assert(R[\"get_or\"]),\"Return the value for key, or fallback when the key is absent.\")\nP[\"merge\"] = R.fn(\"merge\",assert(R[\"merge\"]),\"Return a new map containing entries of left and right; right wins on duplicates.\")\nP[\"map_values\"] = R.fn(\"map_values\",assert(R[\"map_values\"]),\"Return a new map with transform applied to each entry value.\")\nP[\"put\"] = R.fn(\"put\",assert(R[\"put\"]),\"Set a key in place and return the map.\")\nP[\"update\"] = R.fn(\"update\",assert(R[\"update\"]),\"Replace an existing value with transform(value) and return the map.\")\nP[\"abs\"] = R.fn(\"abs\",assert(R[\"abs\"]),\"Return the absolute value.\")\nP[\"min\"] = R.fn(\"min\",assert(R[\"min\"]),\"Return the smaller of two numbers.\")\nP[\"max\"] = R.fn(\"max\",assert(R[\"max\"]),\"Return the larger of two numbers.\")\nP[\"clamp\"] = R.fn(\"clamp\",assert(R[\"clamp\"]),\"Clamp x into the inclusive range [low, high].\")\nP[\"floor\"] = R.fn(\"floor\",assert(R[\"floor\"]),\"Round down to an integer.\")\nP[\"ceil\"] = R.fn(\"ceil\",assert(R[\"ceil\"]),\"Round up to an integer.\")\nP[\"round\"] = R.fn(\"round\",assert(R[\"round\"]),\"Round to the nearest integer, halves away from zero.\")\nP[\"gcd\"] = R.fn(\"gcd\",assert(R[\"gcd\"]),\"Return the greatest common divisor of two integers.\")\nP[\"divmod\"] = R.fn(\"divmod\",assert(R[\"divmod\"]),\"Return the integer quotient and remainder as a tuple.\")\nP[\"parse_int\"] = R.fn(\"parse_int\",assert(R[\"parse_int\"]),\"Parse a decimal integer, returning None when invalid.\")\nP[\"parse_decimal\"] = R.fn(\"parse_decimal\",assert(R[\"parse_decimal\"]),\"Parse a decimal number, returning None when invalid.\")\nP[\"sqrt\"] = R.fn(\"sqrt\",assert(R[\"sqrt\"]),\"Return the square root with high-precision decimal iteration.\")\nP[\"pow\"] = R.fn(\"pow\",assert(R[\"pow\"]),\"Raise x to an integer power.\")\nP[\"random\"] = R.fn(\"random\",assert(R[\"random\"]),\"Return a random decimal in [0, 1).\")\nP[\"random_int\"] = R.fn(\"random_int\",assert(R[\"random_int\"]),\"Return a random integer in [low, high].\")\nP[\"random_seed\"] = R.fn(\"random_seed\",assert(R[\"random_seed\"]),\"Seed the pseudo-random generator.\")\nP[\"cli_args\"] = R.fn(\"cli_args\",assert(R[\"cli_args\"]),\"Return command line arguments as a list of strings.\")\nP[\"env\"] = R.fn(\"env\",assert(R[\"env\"]),\"Read an environment variable as Option'Str.\")\nP[\"read_file\"] = R.fn(\"read_file\",assert(R[\"read_file\"]),\"Read a whole file as Result'Str'Str.\")\nP[\"write_file\"] = R.fn(\"write_file\",assert(R[\"write_file\"]),\"Write text to a file, returning Ok(true) or Err(message).\")\nP[\"read_stdin\"] = R.fn(\"read_stdin\",assert(R[\"read_stdin\"]),\"Read all of standard input as Result'Str'Str.\")\nP[\"exit\"] = R.fn(\"exit\",assert(R[\"exit\"]),\"Exit the process with an integer status code.\")\nP[\"path_join\"] = R.fn(\"path_join\",assert(R[\"path_join\"]),\"Join two path segments.\")\nP[\"path_dirname\"] = R.fn(\"path_dirname\",assert(R[\"path_dirname\"]),\"Return the directory portion of a path.\")\nP[\"path_basename\"] = R.fn(\"path_basename\",assert(R[\"path_basename\"]),\"Return the final component of a path.\")\nP[\"path_ext\"] = R.fn(\"path_ext\",assert(R[\"path_ext\"]),\"Return the final extension including the dot, or an empty string.\")\n\n\n") end

end
return R.None
end end
error("no matching clause for runtime_bundle") end)
v1500["runtime_bundle"] = v1501
end
local v1502 = {__module=true}
do
local v1503
local v1504
local v1505
local v1506
local v1507
local v1508
local v1509
local v1510
local v1511
local v1512
local v1513
local v1514
local v1515
local v1516
local v1517
local v1518
local v1519
local v1520
local v1521
local v1522
local v1523
local v1524
local v1525
local v1526
local v1527
local v1528
local v1529
local v1530
local v1531
local v1532
local v1533
local v1534
local v1535
local v1536
local v1537
v1503 = R.fn("proj_starts_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v1538 = R.patternArg(A,K,0,"s")
local v1539 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v1538),R.call(P["len"],v1539)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1538,R.num("1"),R.call(P["len"],v1539)),v1539)) end

end
return R.None
end end
error("no matching clause for proj_starts_with") end)
v1502["proj_starts_with"] = v1503
v1504 = R.fn("proj_name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v1540 = R.patternArg(A,K,0,"items")
local v1541 = R.patternArg(A,K,1,"want")

do
for v1542 in R.iter(v1540) do
if true then
local v1543 = v1542

if R.bin("==",v1543,v1541) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for proj_name_in_list") end)
v1502["proj_name_in_list"] = v1504
v1505 = R.fn("proj_trim",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1544 = R.patternArg(A,K,0,"s")

do
local v1545 = R.num("1")
local v1546 = R.call(P["len"],v1544)
while (R.bin("<=",v1545,v1546) and ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1544,v1545),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1544,v1545),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1544,v1545),R.num("13")))) do
v1545 = R.assign(v1545,R.bin("+",v1545,R.num("1")))
end
while (R.bin(">=",v1546,v1545) and ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1544,v1546),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1544,v1546),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1544,v1546),R.num("13")))) do
v1546 = R.assign(v1546,R.bin("-",v1546,R.num("1")))
end
if R.bin("<",v1546,v1545) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1544,v1545,v1546) end

end
return R.None
end end
error("no matching clause for proj_trim") end)
v1502["proj_trim"] = v1505
v1506 = R.fn("proj_split_lines",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1547 = R.patternArg(A,K,0,"src")

do
local v1548 = R.list()
local v1549 = R.num("1")
local v1550 = R.num("1")
local v1551 = R.call(P["len"],v1547)
while R.bin("<=",v1550,v1551) do
local v1552 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1547,v1550)
if (R.bin("==",v1552,R.num("10")) or R.bin("==",v1552,R.num("13"))) then
R.call(P["push_back"],v1548,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1547,v1549,R.bin("-",v1550,R.num("1"))))
if ((R.bin("==",v1552,R.num("13")) and R.bin("<=",R.bin("+",v1550,R.num("1")),v1551)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1547,R.bin("+",v1550,R.num("1"))),R.num("10"))) then
v1550 = R.assign(v1550,R.bin("+",v1550,R.num("1")))
end
v1549 = R.assign(v1549,R.bin("+",v1550,R.num("1")))
end
v1550 = R.assign(v1550,R.bin("+",v1550,R.num("1")))
end
if R.bin("<=",v1549,v1551) then
R.call(P["push_back"],v1548,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1547,v1549,v1551))
end
do return v1548 end

end
return R.None
end end
error("no matching clause for proj_split_lines") end)
v1502["proj_split_lines"] = v1506
v1507 = R.fn("proj_find_byte",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","target","from"},false,false) then
local v1553 = R.patternArg(A,K,0,"s")
local v1554 = R.patternArg(A,K,1,"target")
local v1555 = R.patternArg(A,K,2,"from")

do
local v1556 = v1555
local v1557 = R.call(P["len"],v1553)
while R.bin("<=",v1556,v1557) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1553,v1556),v1554) then
do return v1556 end
end
v1556 = R.assign(v1556,R.bin("+",v1556,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_byte") end)
v1502["proj_find_byte"] = v1507
v1508 = R.fn("proj_find_sub",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","needle"},false,false) then
local v1558 = R.patternArg(A,K,0,"s")
local v1559 = R.patternArg(A,K,1,"needle")

do
local v1560 = R.call(P["len"],v1558)
local v1561 = R.call(P["len"],v1559)
if R.bin("==",v1561,R.num("0")) then
do return R.num("1") end
end
local v1562 = R.num("1")
while R.bin("<=",R.bin("-",R.bin("+",v1562,v1561),R.num("1")),v1560) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1558,v1562,R.bin("-",R.bin("+",v1562,v1561),R.num("1"))),v1559) then
do return v1562 end
end
v1562 = R.assign(v1562,R.bin("+",v1562,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_sub") end)
v1502["proj_find_sub"] = v1508
v1509 = R.fn("proj_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1563 = R.patternArg(A,K,0,"s")

do
local v1564 = R.call(v1507,v1563,R.num("34"),R.num("1"))
if R.bin("<",v1564,R.num("0")) then
do return "" end
end
local v1565 = R.call(v1507,v1563,R.num("34"),R.bin("+",v1564,R.num("1")))
if R.bin("<",v1565,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1563,R.bin("+",v1564,R.num("1")),R.bin("-",v1565,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_quoted") end)
v1502["proj_quoted"] = v1509
v1510 = R.fn("proj_all_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1566 = R.patternArg(A,K,0,"s")

do
local v1567 = R.list()
local v1568 = R.num("1")
local v1569 = R.call(P["len"],v1566)
while R.bin("<=",v1568,v1569) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1566,v1568),R.num("34")) then
local v1570 = R.call(v1507,v1566,R.num("34"),R.bin("+",v1568,R.num("1")))
if R.bin("<",v1570,R.num("0")) then
do return v1567 end
end
R.call(P["push_back"],v1567,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1566,R.bin("+",v1568,R.num("1")),R.bin("-",v1570,R.num("1"))))
v1568 = R.assign(v1568,R.bin("+",v1570,R.num("1")))
else
v1568 = R.assign(v1568,R.bin("+",v1568,R.num("1")))
end
end
do return v1567 end

end
return R.None
end end
error("no matching clause for proj_all_quoted") end)
v1502["proj_all_quoted"] = v1510
v1511 = R.fn("proj_attr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"rest","key"},false,false) then
local v1571 = R.patternArg(A,K,0,"rest")
local v1572 = R.patternArg(A,K,1,"key")

do
local v1573 = R.call(v1508,v1571,v1572)
if R.bin("<",v1573,R.num("0")) then
do return "" end
end
local v1574 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1571,R.bin("+",v1573,R.call(P["len"],v1572)),R.call(P["len"],v1571))
local v1575 = R.call(v1507,v1574,R.num("61"),R.num("1"))
if R.bin("<",v1575,R.num("0")) then
do return "" end
end
do return R.call(v1509,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1574,R.bin("+",v1575,R.num("1")),R.call(P["len"],v1574))) end

end
return R.None
end end
error("no matching clause for proj_attr") end)
v1502["proj_attr"] = v1511
v1512 = R.fn("parse_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1576 = R.patternArg(A,K,0,"src")

do
local v1577 = ""
local v1578 = R.list()
local v1579 = R.list()
local v1580 = R.list()
local v1581 = ""
for v1582 in R.iter(R.call(v1506,v1576)) do
if true then
local v1583 = v1582

local v1584 = R.call(v1505,v1583)
if R.bin("==",R.call(P["len"],v1584),R.num("0")) then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1584,R.num("1"),R.num("1")),"#") then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1584,R.num("1"),R.num("1")),"[") then
local v1585 = R.call(v1507,v1584,R.num("93"),R.num("2"))
if R.bin(">",v1585,R.num("0")) then
v1581 = R.assign(v1581,R.call(v1505,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1584,R.num("2"),R.bin("-",v1585,R.num("1")))))
end
elseif R.call(v1503,v1584,"module") then
local v1586 = R.call(v1507,v1584,R.num("61"),R.num("1"))
if R.bin(">",v1586,R.num("0")) then
v1577 = R.assign(v1577,R.call(v1509,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1584,R.bin("+",v1586,R.num("1")),R.call(P["len"],v1584))))
end
elseif R.bin("==",v1581,"dependencies") then
local v1587 = R.call(v1507,v1584,R.num("61"),R.num("1"))
if R.bin(">",v1587,R.num("0")) then
local v1588 = R.call(v1505,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1584,R.num("1"),R.bin("-",v1587,R.num("1"))))
local v1589 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1584,R.bin("+",v1587,R.num("1")),R.call(P["len"],v1584))
R.call(P["push_back"],v1578,R.list(v1588,R.call(v1511,v1589,"git"),R.call(v1511,v1589,"version"),R.call(v1511,v1589,"kind"),R.call(v1511,v1589,"entry")))
end
elseif R.bin("==",v1581,"replace") then
local v1590 = R.call(v1507,v1584,R.num("61"),R.num("1"))
if R.bin(">",v1590,R.num("0")) then
local v1591 = R.call(v1509,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1584,R.num("1"),R.bin("-",v1590,R.num("1"))))
local v1592 = R.call(v1509,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1584,R.bin("+",v1590,R.num("1")),R.call(P["len"],v1584)))
R.call(P["push_back"],v1579,R.list(v1591,v1592))
end
elseif R.bin("==",v1581,"workspace") then
if R.call(v1503,v1584,"members") then
local v1593 = R.call(v1507,v1584,R.num("61"),R.num("1"))
if R.bin(">",v1593,R.num("0")) then
for v1594 in R.iter(R.call(v1510,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1584,R.bin("+",v1593,R.num("1")),R.call(P["len"],v1584)))) do
if true then
local v1595 = v1594

R.call(P["push_back"],v1580,v1595)
end end
end
end
end
end end
do return R.list(v1577,v1578,v1579,v1580) end

end
return R.None
end end
error("no matching clause for parse_manifest") end)
v1502["parse_manifest"] = v1512
v1513 = R.fn("project_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1596 = R.patternArg(A,K,0,"root")

do
local v1597 = R.call(P["read_file"],R.bin("+",v1596,"/simp.toml"))
if R.call(P["is_err"],v1597) then
do return R.list() end
end
do return R.call(v1512,R.call(P["unwrap"],v1597)) end

end
return R.None
end end
error("no matching clause for project_manifest") end)
v1502["project_manifest"] = v1513
v1514 = R.fn("project_is_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"path"},false,false) then
local v1598 = R.patternArg(A,K,0,"path")

do
do return (not R.call(P["is_err"],R.call(P["read_file"],R.bin("+",v1598,"/simp.toml")))) end

end
return R.None
end end
error("no matching clause for project_is_dir") end)
v1502["project_is_dir"] = v1514
v1515 = R.fn("project_entry_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1599 = R.patternArg(A,K,0,"root")

do
local v1600 = R.call(P["read_file"],R.bin("+",v1599,"/src/main.simp"))
local v1601 = R.call(P["read_file"],R.bin("+",v1599,"/src/lib.simp"))
if (not R.call(P["is_err"],v1600)) then
if (not R.call(P["is_err"],v1601)) then
do return R.bin("+",R.bin("+",R.call(P["unwrap"],v1601),"\n"),R.call(P["unwrap"],v1600)) end
end
do return R.call(P["unwrap"],v1600) end
end
if (not R.call(P["is_err"],v1601)) then
do return R.call(P["unwrap"],v1601) end
end
R.call(v352["fail"],"project has neither src/main.simp nor src/lib.simp")
do return "" end

end
return R.None
end end
error("no matching clause for project_entry_source") end)
v1502["project_entry_source"] = v1515
v1516 = R.fn("project_lookup_local",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"local_dirs","repo"},false,false) then
local v1602 = R.patternArg(A,K,0,"local_dirs")
local v1603 = R.patternArg(A,K,1,"repo")

do
local v1604 = R.bin("-",R.call(P["len"],v1602),R.num("1"))
while R.bin(">=",v1604,R.num("0")) do
if R.bin("==",R.get(R.get(v1602,v1604),R.num("0")),v1603) then
do return R.get(R.get(v1602,v1604),R.num("1")) end
end
v1604 = R.assign(v1604,R.bin("-",v1604,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for project_lookup_local") end)
v1502["project_lookup_local"] = v1516
v1517 = R.fn("project_parse_units",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dir","ctx"},false,false) then
local v1605 = R.patternArg(A,K,0,"src")
local v1606 = R.patternArg(A,K,1,"dir")
local v1607 = R.patternArg(A,K,2,"ctx")

do
R.call(v271["set_lex_file"],R.bin("+",v1606,"/lib.simp"))
R.call(v352["set_source_file"],R.bin("+",v1606,"/lib.simp"))
local v1608 = R.call(v271["lex"],v1605)
local v1609 = R.list(v1608,R.num("0"),false,R.list())
local v1610 = R.call(v352["parse_program"],v1609)
R.call(v669["resolve_uses"],v1610,v1606,v1607)
do return v1610 end

end
return R.None
end end
error("no matching clause for project_parse_units") end)
v1502["project_parse_units"] = v1517
v1518 = R.fn("project_local_dirs",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v1611 = R.patternArg(A,K,0,"root")
local v1612 = R.patternArg(A,K,1,"manifest")

do
local v1613 = R.list()
for v1614 in R.iter(R.get(v1612,R.num("3"))) do
if true then
local v1615 = v1614

local v1616 = R.bin("+",R.bin("+",v1611,"/"),v1615)
local v1617 = R.call(v1513,v1616)
if (R.bin(">",R.call(P["len"],v1617),R.num("0")) and R.bin("!=",R.get(v1617,R.num("0")),"")) then
R.call(P["push_back"],v1613,R.list(R.get(v1617,R.num("0")),v1616))
end
end end
for v1618 in R.iter(R.get(v1612,R.num("2"))) do
if true then
local v1619 = v1618

R.call(P["push_back"],v1613,R.list(R.get(v1619,R.num("0")),R.bin("+",R.bin("+",v1611,"/"),R.get(v1619,R.num("1")))))
end end
do return v1613 end

end
return R.None
end end
error("no matching clause for project_local_dirs") end)
v1502["project_local_dirs"] = v1518
v1519 = R.fn("project_load_packages",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","ctx"},false,false) then
local v1620 = R.patternArg(A,K,0,"root")
local v1621 = R.patternArg(A,K,1,"manifest")
local v1622 = R.patternArg(A,K,2,"ctx")

do
local v1623 = R.call(v1518,v1620,v1621)
local v1624 = R.list()
for v1625 in R.iter(R.get(v1621,R.num("1"))) do
if true then
local v1626 = v1625

local v1627 = R.get(v1626,R.num("0"))
local v1628 = R.get(v1626,R.num("1"))
local v1629 = R.get(v1626,R.num("3"))
if (R.bin("==",v1629,"lua") or R.bin("==",v1629,"c")) then
R.call(v352["fail"],R.bin("+",R.bin("+","dependency ",v1627)," requires foreign build support"))
end
local v1630 = R.call(v1516,v1623,v1628)
if R.bin("==",v1630,"") then
R.call(v352["fail"],R.bin("+",R.bin("+","dependency ",v1628)," is not available locally"))
end
local v1631 = R.call(P["read_file"],R.bin("+",v1630,"/src/lib.simp"))
if R.call(P["is_err"],v1631) then
R.call(v352["fail"],R.bin("+",R.bin("+","missing package source ",v1630),"/src/lib.simp"))
end
R.call(P["push_back"],R.get(v1622,R.num("14")),v1627)
R.call(P["push_back"],v1624,R.list(v1627,R.bin("+",v1630,"/src"),R.call(P["unwrap"],v1631)))
end end
for v1632 in R.iter(v1624) do
if true then
local v1633 = v1632

local v1634 = R.call(v1517,R.get(v1633,R.num("2")),R.get(v1633,R.num("1")),v1622)
R.call(P["push_back"],R.get(v1622,R.num("3")),R.list(R.get(v1633,R.num("0")),v1634,R.get(v1633,R.num("2"))))
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_load_packages") end)
v1502["project_load_packages"] = v1519
v1520 = R.fn("proj_hex32",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v1635 = R.patternArg(A,K,0,"n")

do
local v1636 = ""
local v1637 = R.num("0")
while R.bin("<",v1637,R.num("8")) do
local v1638 = R.bin("%",v1635,R.num("16"))
v1636 = R.assign(v1636,R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v1638,R.num("1")),R.bin("+",v1638,R.num("1"))),v1636))
v1635 = R.assign(v1635,R.bin("/",R.bin("-",v1635,v1638),R.num("16")))
v1637 = R.assign(v1637,R.bin("+",v1637,R.num("1")))
end
do return v1636 end

end
return R.None
end end
error("no matching clause for proj_hex32") end)
v1502["proj_hex32"] = v1520
v1521 = R.fn("proj_hash_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1639 = R.patternArg(A,K,0,"s")

do
local v1640 = R.num("5381")
local v1641 = R.num("1")
local v1642 = R.call(P["len"],v1639)
while R.bin("<=",v1641,v1642) do
v1640 = R.assign(v1640,R.bin("%",R.bin("+",R.bin("*",v1640,R.num("33")),R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1639,v1641)),R.num("2147483648")))
v1641 = R.assign(v1641,R.bin("+",v1641,R.num("1")))
end
do return R.call(v1520,v1640) end

end
return R.None
end end
error("no matching clause for proj_hash_text") end)
v1502["proj_hash_text"] = v1521
v1522 = R.fn("proj_sorted_strings",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v1643 = R.patternArg(A,K,0,"items")

do
local v1644 = R.list()
for v1645 in R.iter(v1643) do
if true then
local v1646 = v1645

R.call(P["push_back"],v1644,v1646)
end end
local v1647 = R.list()
while R.bin(">",R.call(P["len"],v1644),R.num("0")) do
local v1648 = R.num("0")
local v1649 = R.num("1")
while R.bin("<",v1649,R.call(P["len"],v1644)) do
if R.bin("<",R.get(v1644,v1649),R.get(v1644,v1648)) then
v1648 = R.assign(v1648,v1649)
end
v1649 = R.assign(v1649,R.bin("+",v1649,R.num("1")))
end
R.call(P["push_back"],v1647,R.get(v1644,v1648))
R.call(P["remove"],v1644,v1648)
end
do return v1647 end

end
return R.None
end end
error("no matching clause for proj_sorted_strings") end)
v1502["proj_sorted_strings"] = v1522
v1523 = R.fn("proj_is_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1650 = R.patternArg(A,K,0,"name")

do
do return ((((((R.bin("==",v1650,".git") or R.bin("==",v1650,"simp.lock")) or R.bin("==",v1650,"vendor")) or R.bin("==",v1650,"dist")) or R.bin("==",v1650,"target")) or R.bin("==",v1650,".simp")) or R.call(v1503,v1650,".simp-")) end

end
return R.None
end end
error("no matching clause for proj_is_ignored") end)
v1502["proj_is_ignored"] = v1523
v1524 = R.fn("proj_tree_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir"},false,false) then
local v1651 = R.patternArg(A,K,0,"dir")

do
local v1652 = R.list()
R.call(v1525,v1651,"",v1652)
do return R.call(v1521,R.call(P["join"],v1652,"\n")) end

end
return R.None
end end
error("no matching clause for proj_tree_hash") end)
v1502["proj_tree_hash"] = v1524
v1525 = R.fn("project_hash_tree_walk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","base","out"},false,false) then
local v1653 = R.patternArg(A,K,0,"dir")
local v1654 = R.patternArg(A,K,1,"base")
local v1655 = R.patternArg(A,K,2,"out")

do
for v1656 in R.iter(R.call(R["list_dir"],v1653)) do
if true then
local v1657 = v1656

if (not R.call(v1523,v1657)) then
local v1658 = R.bin("+",R.bin("+",v1653,"/"),v1657)
local v1659 = v1657
if R.bin("!=",v1654,"") then
v1659 = R.assign(v1659,R.bin("+",R.bin("+",v1654,"/"),v1657))
end
local v1660 = R.call(P["read_file"],v1658)
if R.call(P["is_err"],v1660) then
R.call(v1525,v1658,v1659,v1655)
else
R.call(P["push_back"],v1655,R.bin("+",R.bin("+",v1659,":"),R.call(v1521,R.call(P["unwrap"],v1660))))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_hash_tree_walk") end)
v1502["project_hash_tree_walk"] = v1525
v1526 = R.fn("proj_copy_tree",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dst"},false,false) then
local v1661 = R.patternArg(A,K,0,"src")
local v1662 = R.patternArg(A,K,1,"dst")

do
R.call(R["make_dir"],v1662)
for v1663 in R.iter(R.call(R["list_dir"],v1661)) do
if true then
local v1664 = v1663

if (not R.call(v1523,v1664)) then
local v1665 = R.bin("+",R.bin("+",v1661,"/"),v1664)
local v1666 = R.bin("+",R.bin("+",v1662,"/"),v1664)
local v1667 = R.call(P["read_file"],v1665)
if R.call(P["is_err"],v1667) then
R.call(v1526,v1665,v1666)
else
R.call(P["unwrap"],R.call(P["write_file"],v1666,R.call(P["unwrap"],v1667)))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_copy_tree") end)
v1502["proj_copy_tree"] = v1526
v1527 = R.fn("proj_pair_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pairs","key"},false,false) then
local v1668 = R.patternArg(A,K,0,"pairs")
local v1669 = R.patternArg(A,K,1,"key")

do
for v1670 in R.iter(v1668) do
if true then
local v1671 = v1670

if R.bin("==",R.get(v1671,R.num("0")),v1669) then
do return R.get(v1671,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for proj_pair_find") end)
v1502["proj_pair_find"] = v1527
v1528 = R.fn("proj_hash_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"hashes","repo","version"},false,false) then
local v1672 = R.patternArg(A,K,0,"hashes")
local v1673 = R.patternArg(A,K,1,"repo")
local v1674 = R.patternArg(A,K,2,"version")

do
for v1675 in R.iter(v1672) do
if true then
local v1676 = v1675

if R.bin("==",R.get(v1676,R.num("0")),v1673) then
for v1677 in R.iter(R.get(v1676,R.num("1"))) do
if true then
local v1678 = v1677

if R.bin("==",R.get(v1678,R.num("0")),v1674) then
do return R.get(v1678,R.num("1")) end
end
end end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for proj_hash_find") end)
v1502["proj_hash_find"] = v1528
v1529 = R.fn("proj_collect_deps",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","local_dirs","selected","hashes"},false,false) then
local v1679 = R.patternArg(A,K,0,"root")
local v1680 = R.patternArg(A,K,1,"manifest")
local v1681 = R.patternArg(A,K,2,"local_dirs")
local v1682 = R.patternArg(A,K,3,"selected")
local v1683 = R.patternArg(A,K,4,"hashes")

do
local v1684 = R.list()
for v1685 in R.iter(R.get(v1680,R.num("1"))) do
if true then
local v1686 = v1685

R.call(P["push_back"],v1684,v1686)
end end
local v1687 = R.list()
local v1688 = R.num("0")
while R.bin("<",v1688,R.call(P["len"],v1684)) do
local v1689 = R.get(v1684,v1688)
local v1690 = R.get(v1689,R.num("0"))
local v1691 = R.get(v1689,R.num("1"))
local v1692 = R.get(v1689,R.num("2"))
local v1693 = R.get(v1689,R.num("3"))
if R.bin("==",v1691,"") then
R.call(v352["fail"],R.bin("+",R.bin("+","dependency ",v1690)," has no git repository"))
end
if R.bin("==",v1692,"") then
R.call(v352["fail"],R.bin("+",R.bin("+","dependency ",v1690)," has no version"))
end
local v1694 = R.bin("+",R.bin("+",v1691,"@"),v1692)
if R.bin("==",R.call(v1527,v1687,v1694),"") then
R.call(P["push_back"],v1687,R.list(v1694,"1"))
local v1695 = R.call(v1516,v1681,v1691)
if R.bin("==",v1695,"") then
R.call(v352["fail"],R.bin("+",R.bin("+","dependency ",v1691)," is not available locally"))
end
local v1696 = R.call(v1527,v1682,v1691)
if R.bin("==",v1696,"") then
R.call(P["push_back"],v1682,R.list(v1691,v1692))
elseif R.bin(">",v1692,v1696) then
for v1697 in R.iter(v1682) do
if true then
local v1698 = v1697

if R.bin("==",R.get(v1698,R.num("0")),v1691) then
R.set(v1698,R.num("1"),v1692)
end
end end
end
local v1699 = R.call(v1524,v1695)
local v1700 = R.list()
for v1701 in R.iter(v1683) do
if true then
local v1702 = v1701

if R.bin("==",R.get(v1702,R.num("0")),v1691) then
v1700 = R.assign(v1700,R.get(v1702,R.num("1")))
end
end end
if R.bin("==",R.call(v1527,v1700,v1692),"") then
R.call(P["push_back"],v1700,R.list(v1692,v1699))
end
local v1703 = false
for v1704 in R.iter(v1683) do
if true then
local v1705 = v1704

if R.bin("==",R.get(v1705,R.num("0")),v1691) then
R.set(v1705,R.num("1"),v1700)
v1703 = R.assign(v1703,true)
end
end end
if (not v1703) then
R.call(P["push_back"],v1683,R.list(v1691,v1700))
end
if (R.bin("!=",v1693,"lua") and R.bin("!=",v1693,"c")) then
local v1706 = R.call(v1513,v1695)
for v1707 in R.iter(R.get(v1706,R.num("1"))) do
if true then
local v1708 = v1707

R.call(P["push_back"],v1684,v1708)
end end
end
end
v1688 = R.assign(v1688,R.bin("+",v1688,R.num("1")))
end
do return R.list(v1682,v1683) end

end
return R.None
end end
error("no matching clause for proj_collect_deps") end)
v1502["proj_collect_deps"] = v1529
v1530 = R.fn("proj_lock_has_all",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"text","selected"},false,false) then
local v1709 = R.patternArg(A,K,0,"text")
local v1710 = R.patternArg(A,K,1,"selected")

do
for v1711 in R.iter(v1710) do
if true then
local v1712 = v1711

if (R.bin("<",R.call(v1508,v1709,R.bin("+",R.bin("+","\"",R.get(v1712,R.num("0"))),"\"")),R.num("0")) or R.bin("<",R.call(v1508,v1709,R.bin("+",R.bin("+","\"",R.get(v1712,R.num("1"))),"\"")),R.num("0"))) then
do return false end
end
end end
do return true end

end
return R.None
end end
error("no matching clause for proj_lock_has_all") end)
v1502["proj_lock_has_all"] = v1530
v1531 = R.fn("project_sync",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","locked"},false,false) then
local v1713 = R.patternArg(A,K,0,"root")
local v1714 = R.patternArg(A,K,1,"locked")

do
local v1715 = R.call(v1513,v1713)
if R.bin("==",R.call(P["len"],v1715),R.num("0")) then
R.call(v352["fail"],R.bin("+","not a Simp project: ",v1713))
end
local v1716 = R.call(v1518,v1713,v1715)
local v1717 = R.list()
local v1718 = R.list()
local v1719 = R.call(v1529,v1713,v1715,v1716,v1717,v1718)
v1717 = R.assign(v1717,R.get(v1719,R.num("0")))
v1718 = R.assign(v1718,R.get(v1719,R.num("1")))
local v1720 = R.list()
for v1721 in R.iter(v1717) do
if true then
local v1722 = v1721

R.call(P["push_back"],v1720,R.get(v1722,R.num("0")))
end end
v1720 = R.assign(v1720,R.call(v1522,v1720))
local v1723 = R.bin("+",v1713,"/simp.lock")
local v1724 = R.call(P["read_file"],v1723)
local v1725 = ""
if (not R.call(P["is_err"],v1724)) then
v1725 = R.assign(v1725,R.call(P["unwrap"],v1724))
end
if v1714 then
if R.bin("==",v1725,"") then
R.call(v352["fail"],"simp.lock is missing")
end
if R.bin("<",R.call(v1508,v1725,"\"format\": 1"),R.num("0")) then
R.call(v352["fail"],"invalid simp.lock format")
end
if (not R.call(v1530,v1725,v1717)) then
R.call(v352["fail"],"simp.lock is out of date")
end
do return R["None"] end
end
if (R.bin("!=",v1725,"") and R.call(v1530,v1725,v1717)) then
do return R["None"] end
end
local v1726 = R.call(P["read_file"],R.bin("+",v1713,"/simp.toml"))
local v1727 = ""
if (not R.call(P["is_err"],v1726)) then
v1727 = R.assign(v1727,R.call(v1521,R.call(P["unwrap"],v1726)))
end
local v1728 = R.list("{","  \"format\": 1,",R.bin("+",R.bin("+","  \"root\": \"",v1727),"\","),"  \"selected\": {")
for v1729 in R.iter(v1720) do
if true then
local v1730 = v1729

local v1731 = ","
if R.bin("==",v1730,R.get(v1720,R.bin("-",R.call(P["len"],v1720),R.num("1")))) then
v1731 = R.assign(v1731,"")
end
R.call(P["push_back"],v1728,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","    \"",v1730),"\": \""),R.call(v1527,v1717,v1730)),"\""),v1731))
end end
R.call(P["push_back"],v1728,"  },")
R.call(P["push_back"],v1728,"  \"hashes\": {")
for v1732 in R.iter(v1720) do
if true then
local v1733 = v1732

local v1734 = R.call(v1527,v1717,v1733)
local v1735 = R.call(v1528,v1718,v1733,v1734)
local v1736 = ","
if R.bin("==",v1733,R.get(v1720,R.bin("-",R.call(P["len"],v1720),R.num("1")))) then
v1736 = R.assign(v1736,"")
end
R.call(P["push_back"],v1728,R.bin("+",R.bin("+","    \"",v1733),"\": {"))
R.call(P["push_back"],v1728,R.bin("+",R.bin("+",R.bin("+",R.bin("+","      \"",v1734),"\": \""),v1735),"\""))
R.call(P["push_back"],v1728,R.bin("+","    }",v1736))
end end
R.call(P["push_back"],v1728,"  }")
R.call(P["push_back"],v1728,"}")
R.call(P["unwrap"],R.call(P["write_file"],v1723,R.bin("+",R.call(P["join"],v1728,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_sync") end)
v1502["project_sync"] = v1531
v1532 = R.fn("project_init",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","module"},false,false) then
local v1737 = R.patternArg(A,K,0,"root")
local v1738 = R.patternArg(A,K,1,"module")

do
if R.call(R["path_exists"],R.bin("+",v1737,"/simp.toml")) then
R.call(v352["fail"],R.bin("+","simp.toml already exists in ",v1737))
end
if R.bin("==",v1738,"") then
R.call(v352["fail"],"module path must not be empty")
end
R.call(R["make_dir"],v1737)
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v1737,"/simp.toml"),R.bin("+",R.bin("+","module = \"",v1738),"\"\ntarget = \"luajit\"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_init") end)
v1502["project_init"] = v1532
v1533 = R.fn("proj_dep_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","repo","version","kind","entry"},false,false) then
local v1739 = R.patternArg(A,K,0,"alias")
local v1740 = R.patternArg(A,K,1,"repo")
local v1741 = R.patternArg(A,K,2,"version")
local v1742 = R.patternArg(A,K,3,"kind")
local v1743 = R.patternArg(A,K,4,"entry")

do
local v1744 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1739," = { git = \""),v1740),"\", version = \""),v1741),"\"")
if R.bin("!=",v1742,"") then
v1744 = R.assign(v1744,R.bin("+",R.bin("+",R.bin("+",v1744,", kind = \""),v1742),"\""))
end
if R.bin("!=",v1743,"") then
v1744 = R.assign(v1744,R.bin("+",R.bin("+",R.bin("+",v1744,", entry = \""),v1743),"\""))
end
do return R.bin("+",v1744," }") end

end
return R.None
end end
error("no matching clause for proj_dep_line") end)
v1502["proj_dep_line"] = v1533
v1534 = R.fn("project_add_dependency",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","alias","repo","version","kind","entry"},false,false) then
local v1745 = R.patternArg(A,K,0,"root")
local v1746 = R.patternArg(A,K,1,"alias")
local v1747 = R.patternArg(A,K,2,"repo")
local v1748 = R.patternArg(A,K,3,"version")
local v1749 = R.patternArg(A,K,4,"kind")
local v1750 = R.patternArg(A,K,5,"entry")

do
local v1751 = R.bin("+",v1745,"/simp.toml")
local v1752 = R.call(P["read_file"],v1751)
if R.call(P["is_err"],v1752) then
R.call(v352["fail"],R.bin("+","not a Simp project: ",v1745))
end
local v1753 = R.call(v1506,R.call(P["unwrap"],v1752))
local v1754 = R.call(v1533,v1746,v1747,v1748,v1749,v1750)
local v1755 = R.neg(R.num("1"))
local v1756 = R.call(P["len"],v1753)
local v1757 = R.num("0")
while R.bin("<",v1757,R.call(P["len"],v1753)) do
local v1758 = R.call(v1505,R.get(v1753,v1757))
if (R.bin(">",R.call(P["len"],v1758),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1758,R.num("1"),R.num("1")),"[")) then
local v1759 = R.call(v1507,v1758,R.num("93"),R.num("2"))
local v1760 = ""
if R.bin(">",v1759,R.num("0")) then
v1760 = R.assign(v1760,R.call(v1505,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1758,R.num("2"),R.bin("-",v1759,R.num("1")))))
end
if (R.bin(">=",v1755,R.num("0")) and R.bin("==",v1756,R.call(P["len"],v1753))) then
v1756 = R.assign(v1756,v1757)
end
if R.bin("==",v1760,"dependencies") then
v1755 = R.assign(v1755,v1757)
end
end
v1757 = R.assign(v1757,R.bin("+",v1757,R.num("1")))
end
if R.bin("<",v1755,R.num("0")) then
local v1761 = R.list()
for v1762 in R.iter(v1753) do
if true then
local v1763 = v1762

R.call(P["push_back"],v1761,v1763)
end end
if (R.bin(">",R.call(P["len"],v1761),R.num("0")) and R.bin("!=",R.call(v1505,R.get(v1761,R.bin("-",R.call(P["len"],v1761),R.num("1")))),"")) then
R.call(P["push_back"],v1761,"")
end
R.call(P["push_back"],v1761,"[dependencies]")
R.call(P["push_back"],v1761,v1754)
R.call(P["unwrap"],R.call(P["write_file"],v1751,R.bin("+",R.call(P["join"],v1761,"\n"),"\n")))
do return R["None"] end
end
local v1764 = R.neg(R.num("1"))
local v1765 = R.bin("+",v1755,R.num("1"))
while (R.bin("<",v1765,v1756) and R.bin("<",v1764,R.num("0"))) do
local v1766 = R.call(v1505,R.get(v1753,v1765))
if (R.bin(">",R.call(P["len"],v1766),R.num("0")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1766,R.num("1"),R.num("1")),"#")) then
local v1767 = R.call(v1507,v1766,R.num("61"),R.num("1"))
if (R.bin(">",v1767,R.num("0")) and R.bin("==",R.call(v1505,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1766,R.num("1"),R.bin("-",v1767,R.num("1")))),v1746)) then
v1764 = R.assign(v1764,v1765)
end
end
v1765 = R.assign(v1765,R.bin("+",v1765,R.num("1")))
end
local v1768 = R.list()
v1757 = R.assign(v1757,R.num("0"))
while R.bin("<",v1757,R.call(P["len"],v1753)) do
if (R.bin("<",v1764,R.num("0")) and R.bin("==",v1757,v1756)) then
R.call(P["push_back"],v1768,v1754)
end
if R.bin("==",v1757,v1764) then
R.call(P["push_back"],v1768,v1754)
else
R.call(P["push_back"],v1768,R.get(v1753,v1757))
end
v1757 = R.assign(v1757,R.bin("+",v1757,R.num("1")))
end
if (R.bin("<",v1764,R.num("0")) and R.bin("==",v1756,R.call(P["len"],v1753))) then
R.call(P["push_back"],v1768,v1754)
end
R.call(P["unwrap"],R.call(P["write_file"],v1751,R.bin("+",R.call(P["join"],v1768,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_add_dependency") end)
v1502["project_add_dependency"] = v1534
v1535 = R.fn("proj_collect_use_roots",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","used"},false,false) then
local v1769 = R.patternArg(A,K,0,"dir")
local v1770 = R.patternArg(A,K,1,"used")

do
for v1771 in R.iter(R.call(R["list_dir"],v1769)) do
if true then
local v1772 = v1771

local v1773 = R.bin("+",R.bin("+",v1769,"/"),v1772)
local v1774 = R.call(P["read_file"],v1773)
if R.call(P["is_err"],v1774) then
R.call(v1535,v1773,v1770)
elseif ((R.call(v1503,v1772,"") and R.bin(">=",R.call(P["len"],v1772),R.num("5"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1772,R.bin("-",R.call(P["len"],v1772),R.num("4")),R.call(P["len"],v1772)),".simp")) then
for v1775 in R.iter(R.call(v1506,R.call(P["unwrap"],v1774))) do
if true then
local v1776 = v1775

local v1777 = R.call(v1505,v1776)
if R.call(v1503,v1777,"use ") then
local v1778 = R.call(v1505,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1777,R.num("5"),R.call(P["len"],v1777)))
local v1779 = R.num("1")
while (R.bin("<=",v1779,R.call(P["len"],v1778)) and ((((R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1778,v1779),R.num("48")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1778,v1779),R.num("57"))) or (R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1778,v1779),R.num("65")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1778,v1779),R.num("90")))) or (R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1778,v1779),R.num("97")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1778,v1779),R.num("122")))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1778,v1779),R.num("95")))) do
v1779 = R.assign(v1779,R.bin("+",v1779,R.num("1")))
end
local v1780 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1778,R.num("1"),R.bin("-",v1779,R.num("1")))
if (R.bin("!=",v1780,"") and (not R.call(v1504,v1770,v1780))) then
R.call(P["push_back"],v1770,v1780)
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
v1502["proj_collect_use_roots"] = v1535
v1536 = R.fn("project_tidy",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1781 = R.patternArg(A,K,0,"root")

do
local v1782 = R.call(v1513,v1781)
if R.bin("==",R.call(P["len"],v1782),R.num("0")) then
R.call(v352["fail"],R.bin("+","not a Simp project: ",v1781))
end
local v1783 = R.list()
R.call(v1535,R.bin("+",v1781,"/src"),v1783)
local v1784 = R.bin("+",v1781,"/simp.toml")
local v1785 = R.call(P["read_file"],v1784)
if R.call(P["is_err"],v1785) then
do return R["None"] end
end
local v1786 = R.call(v1506,R.call(P["unwrap"],v1785))
local v1787 = R.list()
local v1788 = false
for v1789 in R.iter(v1786) do
if true then
local v1790 = v1789

local v1791 = R.call(v1505,v1790)
if (R.bin(">",R.call(P["len"],v1791),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1791,R.num("1"),R.num("1")),"[")) then
local v1792 = R.call(v1507,v1791,R.num("93"),R.num("2"))
local v1793 = ""
if R.bin(">",v1792,R.num("0")) then
v1793 = R.assign(v1793,R.call(v1505,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1791,R.num("2"),R.bin("-",v1792,R.num("1")))))
end
v1788 = R.assign(v1788,R.bin("==",v1793,"dependencies"))
R.call(P["push_back"],v1787,v1790)
elseif ((v1788 and R.bin(">",R.call(P["len"],v1791),R.num("0"))) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1791,R.num("1"),R.num("1")),"#")) then
local v1794 = R.call(v1507,v1791,R.num("61"),R.num("1"))
if R.bin(">",v1794,R.num("0")) then
local v1795 = R.call(v1505,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1791,R.num("1"),R.bin("-",v1794,R.num("1"))))
if R.call(v1504,v1783,v1795) then
R.call(P["push_back"],v1787,v1790)
end
else
do local unused = R["None"] end
end
else
R.call(P["push_back"],v1787,v1790)
end
end end
R.call(P["unwrap"],R.call(P["write_file"],v1784,R.bin("+",R.call(P["join"],v1787,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_tidy") end)
v1502["project_tidy"] = v1536
v1537 = R.fn("project_vendor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1796 = R.patternArg(A,K,0,"root")

do
R.call(v1531,v1796,true)
local v1797 = R.call(v1513,v1796)
local v1798 = R.call(v1518,v1796,v1797)
local v1799 = R.list()
local v1800 = R.list()
local v1801 = R.call(v1529,v1796,v1797,v1798,v1799,v1800)
v1799 = R.assign(v1799,R.get(v1801,R.num("0")))
local v1802 = R.bin("+",v1796,"/vendor")
if R.call(R["path_exists"],v1802) then
R.call(v352["fail"],R.bin("+","refusing to overwrite existing ",v1802))
end
R.call(R["make_dir"],v1802)
local v1803 = R.list("[packages]")
for v1804 in R.iter(v1799) do
if true then
local v1805 = v1804

local v1806 = R.get(v1805,R.num("0"))
local v1807 = R.get(v1805,R.num("1"))
local v1808 = R.call(v1516,v1798,v1806)
local v1809 = R.call(v1521,v1806)
R.call(v1526,v1808,R.bin("+",R.bin("+",v1802,"/"),v1809))
R.call(P["push_back"],v1803,R.bin("+",R.bin("+","[packages.\"",v1806),"\"]"))
R.call(P["push_back"],v1803,R.bin("+",R.bin("+","dir = \"",v1809),"\""))
R.call(P["push_back"],v1803,R.bin("+",R.bin("+","version = \"",v1807),"\""))
end end
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v1802,"/index.toml"),R.bin("+",R.call(P["join"],v1803,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_vendor") end)
v1502["project_vendor"] = v1537
end
local v1810
v1810 = R.fn("new_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list(R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(R.num("0")),R.list(),R.list(),R.list()) end

end
return R.None
end end
error("no matching clause for new_ctx") end)
local v1811
v1811 = R.fn("ctx_digest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","ctx"},false,false) then
local v1812 = R.patternArg(A,K,0,"src")
local v1813 = R.patternArg(A,K,1,"ctx")

do
local v1814 = R.list(v1812)
for v1815 in R.iter(R.get(v1813,R.num("3"))) do
if true then
local v1816 = v1815

if R.bin(">",R.call(P["len"],v1816),R.num("2")) then
R.call(P["push_back"],v1814,R.get(v1816,R.num("2")))
end
end end
do return R.call(v1502["proj_hash_text"],R.call(P["join"],v1814,"\n")) end

end
return R.None
end end
error("no matching clause for ctx_digest") end)
local v1817
v1817 = R.fn("build_cache_read",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output","digest"},false,false) then
local v1818 = R.patternArg(A,K,0,"root")
local v1819 = R.patternArg(A,K,1,"output")
local v1820 = R.patternArg(A,K,2,"digest")

do
local v1821 = R.call(P["read_file"],R.bin("+",v1818,"/.simp/cache/build.json"))
if R.call(P["is_err"],v1821) then
do return false end
end
local v1822 = R.bin("+",R.bin("+",R.bin("+",v1820,"\n"),v1819),"\n")
do return (R.bin("==",R.call(P["unwrap"],v1821),v1822) and R.call(R["path_exists"],v1819)) end

end
return R.None
end end
error("no matching clause for build_cache_read") end)
local v1823
v1823 = R.fn("build_cache_write",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output","digest"},false,false) then
local v1824 = R.patternArg(A,K,0,"root")
local v1825 = R.patternArg(A,K,1,"output")
local v1826 = R.patternArg(A,K,2,"digest")

do
R.call(R["make_dir"],R.bin("+",v1824,"/.simp/cache"))
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v1824,"/.simp/cache/build.json"),R.bin("+",R.bin("+",R.bin("+",v1826,"\n"),v1825),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for build_cache_write") end)
local v1827
v1827 = R.fn("compile_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v1828 = R.patternArg(A,K,0,"input")
local v1829 = R.patternArg(A,K,1,"output")

do
local v1830 = R.call(P["read_file"],v1828)
if R.call(P["is_err"],v1830) then
R.call(v352["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v1828),": "),R.call(R["str"],R.call(P["unwrap_err"],v1830))))
end
local v1831 = R.call(P["unwrap"],v1830)
R.call(v271["set_lex_file"],v1828)
R.call(v352["set_source_file"],v1828)
local v1832 = R.call(v271["lex"],v1831)
local v1833 = R.list(v1832,R.num("0"),false,R.list())
local v1834 = R.call(v352["parse_program"],v1833)
local v1835 = R.call(v1810)
R.call(v669["resolve_uses"],v1834,R.call(P["path_dirname"],v1828),v1835)
local v1836 = R.call(v857["gen_program"],v1834,v1835)
R.call(P["unwrap"],R.call(P["write_file"],v1829,R.bin("+",R.bin("+",R.bin("+",R.call(v1500["runtime_bundle"]),"\n"),v1836),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_file") end)
local v1837
v1837 = R.fn("compile_project",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output"},false,false) then
local v1838 = R.patternArg(A,K,0,"root")
local v1839 = R.patternArg(A,K,1,"output")

do
local v1840 = R.call(v1502["project_manifest"],v1838)
if R.bin("==",R.call(P["len"],v1840),R.num("0")) then
R.call(v352["fail"],R.bin("+","not a Simp project: ",v1838))
end
local v1841 = R.call(v1502["project_entry_source"],v1838)
local v1842 = R.bin("+",v1838,"/src/main.simp")
if (not R.call(R["path_exists"],v1842)) then
v1842 = R.assign(v1842,R.bin("+",v1838,"/src/lib.simp"))
end
R.call(v271["set_lex_file"],v1842)
R.call(v352["set_source_file"],v1842)
local v1843 = R.call(v271["lex"],v1841)
local v1844 = R.list(v1843,R.num("0"),false,R.list())
local v1845 = R.call(v352["parse_program"],v1844)
local v1846 = R.call(v1810)
R.call(v1502["project_load_packages"],v1838,v1840,v1846)
R.call(v669["resolve_uses"],v1845,R.bin("+",v1838,"/src"),v1846)
local v1847 = R.call(v1811,v1841,v1846)
if R.call(v1817,v1838,v1839,v1847) then
do return R["None"] end
end
local v1848 = R.call(v857["gen_program"],v1845,v1846)
R.call(P["unwrap"],R.call(P["write_file"],v1839,R.bin("+",R.bin("+",R.bin("+",R.call(v1500["runtime_bundle"]),"\n"),v1848),"\n")))
R.call(v1823,v1838,v1839,v1847)
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_project") end)
local v1849
v1849 = R.fn("compile_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v1850 = R.patternArg(A,K,0,"input")
local v1851 = R.patternArg(A,K,1,"output")

do
if R.call(v1502["project_is_dir"],v1850) then
R.call(v1837,v1850,v1851)
else
R.call(v1827,v1850,v1851)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_input") end)
local v1852
v1852 = R.fn("output_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v1853 = R.patternArg(A,K,0,"input")

do
if (R.bin(">=",R.call(P["len"],v1853),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1853,R.bin("-",R.call(P["len"],v1853),R.num("4")),R.call(P["len"],v1853)),".simp")) then
do return R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1853,R.num("1"),R.bin("-",R.call(P["len"],v1853),R.num("5"))),".lua") end
end
if R.call(v1502["project_is_dir"],v1853) then
do return R.bin("+",v1853,"/main.lua") end
end
do return R.bin("+",v1853,".lua") end

end
return R.None
end end
error("no matching clause for output_name") end)
local v1854
v1854 = R.fn("check_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v1855 = R.patternArg(A,K,0,"input")

do
if R.call(v1502["project_is_dir"],v1855) then
local v1856 = R.call(v1502["project_manifest"],v1855)
local v1857 = R.call(v1502["project_entry_source"],v1855)
local v1858 = R.bin("+",v1855,"/src/main.simp")
if (not R.call(R["path_exists"],v1858)) then
v1858 = R.assign(v1858,R.bin("+",v1855,"/src/lib.simp"))
end
R.call(v271["set_lex_file"],v1858)
R.call(v352["set_source_file"],v1858)
local v1859 = R.call(v271["lex"],v1857)
local v1860 = R.list(v1859,R.num("0"),false,R.list())
local v1861 = R.call(v352["parse_program"],v1860)
local v1862 = R.call(v1810)
R.call(v1502["project_load_packages"],v1855,v1856,v1862)
R.call(v669["resolve_uses"],v1861,R.bin("+",v1855,"/src"),v1862)
R.call(v857["gen_program"],v1861,v1862)
else
local v1863 = R.call(P["read_file"],v1855)
if R.call(P["is_err"],v1863) then
R.call(v352["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v1855),": "),R.call(R["str"],R.call(P["unwrap_err"],v1863))))
end
R.call(v271["set_lex_file"],v1855)
R.call(v352["set_source_file"],v1855)
local v1864 = R.call(v271["lex"],R.call(P["unwrap"],v1863))
local v1865 = R.list(v1864,R.num("0"),false,R.list())
local v1866 = R.call(v352["parse_program"],v1865)
local v1867 = R.call(v1810)
R.call(v669["resolve_uses"],v1866,R.call(P["path_dirname"],v1855),v1867)
R.call(v857["gen_program"],v1866,v1867)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_input") end)
local v1868
v1868 = R.fn("run_build_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v1869 = R.patternArg(A,K,0,"args")

do
local v1870 = ""
local v1871 = R.list()
local v1872 = R.num("0")
while R.bin("<",v1872,R.call(P["len"],v1869)) do
local v1873 = R.get(v1869,v1872)
if (R.bin("==",v1873,"-o") or R.bin("==",v1873,"--output")) then
if R.bin(">=",R.bin("+",v1872,R.num("1")),R.call(P["len"],v1869)) then
R.call(v352["fail"],R.bin("+","missing output path after ",v1873))
end
v1870 = R.assign(v1870,R.get(v1869,R.bin("+",v1872,R.num("1"))))
v1872 = R.assign(v1872,R.bin("+",v1872,R.num("2")))
elseif (R.bin("==",v1873,"--bundle") or R.bin("==",v1873,"--locked")) then
v1872 = R.assign(v1872,R.bin("+",v1872,R.num("1")))
elseif (R.bin(">",R.call(P["len"],v1873),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1873,R.num("1"),R.num("2")),"--")) then
v1872 = R.assign(v1872,R.bin("+",v1872,R.num("1")))
else
R.call(P["push_back"],v1871,v1873)
v1872 = R.assign(v1872,R.bin("+",v1872,R.num("1")))
end
end
local v1874 = "."
if R.bin(">",R.call(P["len"],v1871),R.num("1")) then
R.call(v352["fail"],"usage: simpc build [--bundle] [-o OUTPUT] [INPUT]")
end
if R.bin("==",R.call(P["len"],v1871),R.num("1")) then
v1874 = R.assign(v1874,R.get(v1871,R.num("0")))
end
if R.bin("==",v1870,"") then
v1870 = R.assign(v1870,R.call(v1852,v1874))
end
R.call(v1849,v1874,v1870)
do return R["None"] end

end
return R.None
end end
error("no matching clause for run_build_cli") end)
local v1875
v1875 = R.fn("split_at_version",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"spec"},false,false) then
local v1876 = R.patternArg(A,K,0,"spec")

do
local v1877 = R.call(P["len"],v1876)
while (R.bin(">=",v1877,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1876,v1877),R.num("64"))) do
v1877 = R.assign(v1877,R.bin("-",v1877,R.num("1")))
end
if (R.bin("<=",v1877,R.num("1")) or R.bin("==",v1877,R.call(P["len"],v1876))) then
R.call(v352["fail"],"expected REPO@v1.2.3")
end
do return R.list(R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1876,R.num("1"),R.bin("-",v1877,R.num("1"))),R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1876,R.bin("+",v1877,R.num("1")),R.call(P["len"],v1876))) end

end
return R.None
end end
error("no matching clause for split_at_version") end)
local v1878
v1878 = R.fn("repo_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo"},false,false) then
local v1879 = R.patternArg(A,K,0,"repo")

do
local v1880 = R.call(P["len"],v1879)
while (R.bin(">=",v1880,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1879,v1880),R.num("47"))) do
v1880 = R.assign(v1880,R.bin("-",v1880,R.num("1")))
end
local v1881 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1879,R.bin("+",v1880,R.num("1")),R.call(P["len"],v1879))
if (R.bin(">=",R.call(P["len"],v1881),R.num("4")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1881,R.bin("-",R.call(P["len"],v1881),R.num("3")),R.call(P["len"],v1881)),".git")) then
v1881 = R.assign(v1881,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1881,R.num("1"),R.bin("-",R.call(P["len"],v1881),R.num("4"))))
end
if R.bin("==",R.call(P["len"],v1881),R.num("0")) then
R.call(v352["fail"],"cannot derive dependency alias")
end
local v1882 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1881,R.num("1"))
if (R.bin(">=",v1882,R.num("97")) and R.bin("<=",v1882,R.num("122"))) then
v1881 = R.assign(v1881,R.bin("+",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.bin("-",v1882,R.num("32"))),R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1881,R.num("2"),R.call(P["len"],v1881))))
end
do return v1881 end

end
return R.None
end end
error("no matching clause for repo_alias") end)
local v1883
v1883 = R.fn("run_add_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v1884 = R.patternArg(A,K,0,"args")

do
local v1885 = ""
local v1886 = ""
local v1887 = ""
local v1888 = R.list()
local v1889 = R.num("0")
while R.bin("<",v1889,R.call(P["len"],v1884)) do
local v1890 = R.get(v1884,v1889)
if (R.bin("==",v1890,"--kind") or R.bin("==",v1890,"--entry")) then
if R.bin(">=",R.bin("+",v1889,R.num("1")),R.call(P["len"],v1884)) then
R.call(v352["fail"],R.bin("+","missing value after ",v1890))
end
if R.bin("==",v1890,"--kind") then
v1886 = R.assign(v1886,R.get(v1884,R.bin("+",v1889,R.num("1"))))
else
v1887 = R.assign(v1887,R.get(v1884,R.bin("+",v1889,R.num("1"))))
end
v1889 = R.assign(v1889,R.bin("+",v1889,R.num("2")))
elseif (R.bin(">",R.call(P["len"],v1890),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1890,R.num("1"),R.num("2")),"--")) then
v1889 = R.assign(v1889,R.bin("+",v1889,R.num("1")))
else
R.call(P["push_back"],v1888,v1890)
v1889 = R.assign(v1889,R.bin("+",v1889,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v1888),R.num("1")) then
local v1891 = R.call(v1875,R.get(v1888,R.num("0")))
v1885 = R.assign(v1885,R.call(v1878,R.get(v1891,R.num("0"))))
R.call(v1502["project_add_dependency"],".",v1885,R.get(v1891,R.num("0")),R.get(v1891,R.num("1")),v1886,v1887)
elseif R.bin("==",R.call(P["len"],v1888),R.num("2")) then
local v1892 = R.call(v1875,R.get(v1888,R.num("1")))
R.call(v1502["project_add_dependency"],".",R.get(v1888,R.num("0")),R.get(v1892,R.num("0")),R.get(v1892,R.num("1")),v1886,v1887)
else
R.call(v352["fail"],"usage: simpc add [--kind KIND] [--entry FILE] [Alias] REPO@v1.2.3")
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for run_add_cli") end)
local v1893
v1893 = R.fn("main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v1894 = R.call(P["cli_args"])
if R.bin("==",R.call(P["len"],v1894),R.num("0")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua | simpc build [-o OUTPUT] [INPUT] | simpc check [INPUT] | simpc init/sync/tidy/add/vendor")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
if R.bin("==",R.get(v1894,R.num("0")),"build") then
R.call(v1868,R.dot(v1894,"slice",P["slice"],R.num("1"),R.call(P["len"],v1894)))
do return R["None"] end
end
if R.bin("==",R.get(v1894,R.num("0")),"check") then
local v1895 = "."
if R.bin(">",R.call(P["len"],v1894),R.num("1")) then
v1895 = R.assign(v1895,R.get(v1894,R.num("1")))
end
R.call(v1854,v1895)
do return R["None"] end
end
if R.bin("==",R.get(v1894,R.num("0")),"init") then
if R.bin("!=",R.call(P["len"],v1894),R.num("2")) then
R.call(v352["fail"],"usage: simpc init MODULE")
end
R.call(v1502["project_init"],".",R.get(v1894,R.num("1")))
do return R["None"] end
end
if R.bin("==",R.get(v1894,R.num("0")),"sync") then
local v1896 = false
if (R.bin(">",R.call(P["len"],v1894),R.num("1")) and R.bin("==",R.get(v1894,R.num("1")),"--locked")) then
v1896 = R.assign(v1896,true)
end
R.call(v1502["project_sync"],".",v1896)
do return R["None"] end
end
if R.bin("==",R.get(v1894,R.num("0")),"tidy") then
R.call(v1502["project_tidy"],".")
do return R["None"] end
end
if R.bin("==",R.get(v1894,R.num("0")),"add") then
R.call(v1883,R.dot(v1894,"slice",P["slice"],R.num("1"),R.call(P["len"],v1894)))
do return R["None"] end
end
if R.bin("==",R.get(v1894,R.num("0")),"vendor") then
R.call(v1502["project_vendor"],".")
do return R["None"] end
end
if R.bin("==",R.get(v1894,R.num("0")),"-o") then
if R.bin("<",R.call(P["len"],v1894),R.num("3")) then
R.call(v352["fail"],"usage: simpc -o OUTPUT INPUT")
end
R.call(v1849,R.get(v1894,R.num("2")),R.get(v1894,R.num("1")))
do return R["None"] end
end
if R.bin("<",R.call(P["len"],v1894),R.num("2")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
R.call(v1849,R.get(v1894,R.num("0")),R.get(v1894,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for main") end)
R.call(v1893)

end
