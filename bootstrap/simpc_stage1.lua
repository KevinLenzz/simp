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
local v272
v272 = R.fn("is_letter",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v273 = R.patternArg(A,K,0,"c")

do
do return (((R.bin(">=",v273,R.num("65")) and R.bin("<=",v273,R.num("90"))) or (R.bin(">=",v273,R.num("97")) and R.bin("<=",v273,R.num("122")))) or R.bin("==",v273,R.num("95"))) end

end
return R.None
end end
error("no matching clause for is_letter") end)
v271["is_letter"] = v272
local v274
v274 = R.fn("is_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v275 = R.patternArg(A,K,0,"c")

do
do return (R.bin(">=",v275,R.num("48")) and R.bin("<=",v275,R.num("57"))) end

end
return R.None
end end
error("no matching clause for is_digit") end)
v271["is_digit"] = v274
local v276
v276 = R.fn("is_space",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v277 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v277,R.num("32")) or R.bin("==",v277,R.num("9"))) end

end
return R.None
end end
error("no matching clause for is_space") end)
v271["is_space"] = v276
local v278
v278 = R.fn("is_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v279 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v279,R.num("10")) or R.bin("==",v279,R.num("13"))) end

end
return R.None
end end
error("no matching clause for is_newline") end)
v271["is_newline"] = v278
local v280
v280 = R.fn("newline_len",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","i","n"},false,false) then
local v281 = R.patternArg(A,K,0,"src")
local v282 = R.patternArg(A,K,1,"i")
local v283 = R.patternArg(A,K,2,"n")

do
if (((R.bin("<=",v282,v283) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v281,v282),R.num("13"))) and R.bin("<=",R.bin("+",v282,R.num("1")),v283)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v281,R.bin("+",v282,R.num("1"))),R.num("10"))) then
do return R.num("2") end
end
do return R.num("1") end

end
return R.None
end end
error("no matching clause for newline_len") end)
v271["newline_len"] = v280
local v284
v284 = R.fn("lex_at_line_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v285 = R.patternArg(A,K,0,"st")

do
if ((not R.get(v285,R.num("3"))) or R.bin("!=",R.get(v285,R.num("4")),R.num("0"))) then
do return true end
end
local v286 = R.get(v285,R.num("0"))
local v287 = R.get(v285,R.num("2"))
local v288 = R.get(v285,R.num("1"))
local v289 = R.num("0")
while (R.bin("<=",v288,v287) and R.call(v276,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v286,v288))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v286,v288),R.num("9")) then
v289 = R.assign(v289,R.bin("+",v289,R.num("4")))
else
v289 = R.assign(v289,R.bin("+",v289,R.num("1")))
end
v288 = R.assign(v288,R.bin("+",v288,R.num("1")))
end
if R.bin(">",v288,v287) then
R.set(v285,R.num("1"),v288)
do return false end
end
local v290 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v286,v288)
if R.call(v278,v290) then
v288 = R.assign(v288,R.bin("+",v288,R.call(v280,v286,v288,v287)))
R.set(v285,R.num("1"),v288)
do return false end
end
if ((R.bin("==",v290,R.num("47")) and R.bin("<=",R.bin("+",v288,R.num("1")),v287)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v286,R.bin("+",v288,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v288,v287) and (not R.call(v278,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v286,v288)))) do
v288 = R.assign(v288,R.bin("+",v288,R.num("1")))
end
R.set(v285,R.num("1"),v288)
do return false end
end
local v291 = R.get(v285,R.num("6"))
local v292 = R.get(v291,R.bin("-",R.call(P["len"],v291),R.num("1")))
if R.bin(">",v289,v292) then
local v293 = R.get(v285,R.num("5"))
local v294 = R.bin("-",R.call(P["len"],v293),R.num("1"))
while (R.bin(">=",v294,R.num("0")) and R.bin("==",R.get(R.get(v293,v294),R.num("0")),"nl")) do
v294 = R.assign(v294,R.bin("-",v294,R.num("1")))
end
if (R.bin(">=",v294,R.num("0")) and (R.bin("==",R.get(R.get(v293,v294),R.num("1")),"|") or R.bin("==",R.get(R.get(v293,v294),R.num("1")),"||"))) then
R.set(v285,R.num("1"),v288)
R.set(v285,R.num("3"),false)
do return true end
end
R.call(P["push_back"],v291,v289)
R.call(P["push_back"],R.get(v285,R.num("5")),R.list("indent",""))
elseif R.bin("<",v289,v292) then
while (R.bin(">",R.call(P["len"],v291),R.num("1")) and R.bin("<",v289,R.get(v291,R.bin("-",R.call(P["len"],v291),R.num("1"))))) do
R.call(P["remove"],v291,R.bin("-",R.call(P["len"],v291),R.num("1")))
R.call(P["push_back"],R.get(v285,R.num("5")),R.list("dedent",""))
end
end
R.set(v285,R.num("1"),v288)
R.set(v285,R.num("3"),false)
do return true end

end
return R.None
end end
error("no matching clause for lex_at_line_start") end)
v271["lex_at_line_start"] = v284
local v295
v295 = R.fn("scan_one",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v296 = R.patternArg(A,K,0,"st")

do
local v297 = R.get(v296,R.num("0"))
local v298 = R.get(v296,R.num("2"))
local v299 = R.get(v296,R.num("1"))
local v300 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v299)
if R.call(v276,v300) then
R.set(v296,R.num("1"),R.bin("+",v299,R.num("1")))
do return R["None"] end
end
if R.call(v278,v300) then
if R.bin("==",R.get(v296,R.num("4")),R.num("0")) then
R.call(P["push_back"],R.get(v296,R.num("5")),R.list("nl","\n"))
R.set(v296,R.num("3"),true)
end
R.set(v296,R.num("1"),R.bin("+",v299,R.call(v280,v297,v299,v298)))
do return R["None"] end
end
if ((R.bin("==",v300,R.num("47")) and R.bin("<=",R.bin("+",v299,R.num("1")),v298)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v299,R.num("1"))),R.num("47"))) then
local v301 = v299
while (R.bin("<=",v301,v298) and (not R.call(v278,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v301)))) do
v301 = R.assign(v301,R.bin("+",v301,R.num("1")))
end
R.set(v296,R.num("1"),v301)
do return R["None"] end
end
if ((R.bin("==",v300,R.num("47")) and R.bin("<=",R.bin("+",v299,R.num("1")),v298)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v299,R.num("1"))),R.num("42"))) then
local v302 = R.bin("+",v299,R.num("2"))
while (R.bin("<=",R.bin("+",v302,R.num("1")),v298) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v302),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v302,R.num("1"))),R.num("47"))))) do
v302 = R.assign(v302,R.bin("+",v302,R.num("1")))
end
R.set(v296,R.num("1"),R.bin("+",v302,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v300,R.num("40")) and R.bin("<=",R.bin("+",v299,R.num("2")),v298)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v299,R.num("1"))),R.num("42"))) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v299,R.num("2"))),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v299,R.num("2"))),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v299,R.num("2"))),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v299,R.num("2"))),R.num("13")))) then
local v303 = R.bin("+",v299,R.num("2"))
while (R.bin("<=",R.bin("+",v303,R.num("1")),v298) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v303),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v303,R.num("1"))),R.num("41"))))) do
v303 = R.assign(v303,R.bin("+",v303,R.num("1")))
end
R.call(P["push_back"],R.get(v296,R.num("5")),R.list("doc",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v297,R.bin("+",v299,R.num("2")),R.bin("-",v303,R.num("1")))))
R.set(v296,R.num("1"),R.bin("+",v303,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v300,R.num("34")) and R.bin("<=",R.bin("+",v299,R.num("2")),v298)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v299,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v299,R.num("2"))),R.num("34"))) then
local v304 = R.bin("+",v299,R.num("3"))
while R.bin("<=",R.bin("+",v304,R.num("2")),v298) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v304),R.num("92")) then
v304 = R.assign(v304,R.bin("+",v304,R.num("2")))
elseif ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v304),R.num("34")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v304,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v304,R.num("2"))),R.num("34"))) then
v304 = R.assign(v304,R.bin("+",v304,R.num("3")))
break
else
v304 = R.assign(v304,R.bin("+",v304,R.num("1")))
end
end
R.call(P["push_back"],R.get(v296,R.num("5")),R.list("str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v297,v299,R.bin("-",v304,R.num("1")))))
R.set(v296,R.num("1"),v304)
do return R["None"] end
end
if R.bin("==",v300,R.num("34")) then
local v305 = R.bin("+",v299,R.num("1"))
while R.bin("<=",v305,v298) do
local v306 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v305)
if R.bin("==",v306,R.num("92")) then
v305 = R.assign(v305,R.bin("+",v305,R.num("2")))
elseif R.bin("==",v306,R.num("34")) then
v305 = R.assign(v305,R.bin("+",v305,R.num("1")))
break
else
v305 = R.assign(v305,R.bin("+",v305,R.num("1")))
end
end
R.call(P["push_back"],R.get(v296,R.num("5")),R.list("str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v297,v299,R.bin("-",v305,R.num("1")))))
R.set(v296,R.num("1"),v305)
do return R["None"] end
end
if R.bin("==",v300,R.num("96")) then
local v307 = R.bin("+",v299,R.num("1"))
while (R.bin("<=",v307,v298) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v307),R.num("96"))) do
v307 = R.assign(v307,R.bin("+",v307,R.num("1")))
end
v307 = R.assign(v307,R.bin("+",v307,R.num("1")))
R.call(P["push_back"],R.get(v296,R.num("5")),R.list("str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v297,v299,R.bin("-",v307,R.num("1")))))
R.set(v296,R.num("1"),v307)
do return R["None"] end
end
if R.call(v274,v300) then
local v308 = v299
while (R.bin("<=",v308,v298) and R.call(v274,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v308))) do
v308 = R.assign(v308,R.bin("+",v308,R.num("1")))
end
if ((R.bin("<=",R.bin("+",v308,R.num("1")),v298) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v308),R.num("46"))) and R.call(v274,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v308,R.num("1"))))) then
v308 = R.assign(v308,R.bin("+",v308,R.num("1")))
while (R.bin("<=",v308,v298) and R.call(v274,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v308))) do
v308 = R.assign(v308,R.bin("+",v308,R.num("1")))
end
end
if (R.bin("<=",v308,v298) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v308),R.num("101")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v308),R.num("69")))) then
local v309 = R.bin("+",v308,R.num("1"))
if (R.bin("<=",v309,v298) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v309),R.num("43")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v309),R.num("45")))) then
v309 = R.assign(v309,R.bin("+",v309,R.num("1")))
end
if (R.bin("<=",v309,v298) and R.call(v274,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v309))) then
v308 = R.assign(v308,v309)
while (R.bin("<=",v308,v298) and R.call(v274,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v308))) do
v308 = R.assign(v308,R.bin("+",v308,R.num("1")))
end
end
end
R.call(P["push_back"],R.get(v296,R.num("5")),R.list("num",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v297,v299,R.bin("-",v308,R.num("1")))))
R.set(v296,R.num("1"),v308)
do return R["None"] end
end
if ((R.bin("==",v300,R.num("64")) and R.bin("<=",R.bin("+",v299,R.num("1")),v298)) and R.call(v272,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v299,R.num("1"))))) then
local v310 = R.bin("+",v299,R.num("1"))
while (R.bin("<=",v310,v298) and (R.call(v272,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v310)) or R.call(v274,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v310)))) do
v310 = R.assign(v310,R.bin("+",v310,R.num("1")))
end
R.call(P["push_back"],R.get(v296,R.num("5")),R.list("atom",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v297,v299,R.bin("-",v310,R.num("1")))))
R.set(v296,R.num("1"),v310)
do return R["None"] end
end
if ((R.bin("==",v300,R.num("36")) and R.bin("<=",R.bin("+",v299,R.num("1")),v298)) and R.call(v272,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,R.bin("+",v299,R.num("1"))))) then
local v311 = R.bin("+",v299,R.num("1"))
while (R.bin("<=",v311,v298) and (R.call(v272,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v311)) or R.call(v274,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v311)))) do
v311 = R.assign(v311,R.bin("+",v311,R.num("1")))
end
R.call(P["push_back"],R.get(v296,R.num("5")),R.list("name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v297,v299,R.bin("-",v311,R.num("1")))))
R.set(v296,R.num("1"),v311)
do return R["None"] end
end
if R.call(v272,v300) then
local v312 = v299
while (R.bin("<=",v312,v298) and (R.call(v272,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v312)) or R.call(v274,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v297,v312)))) do
v312 = R.assign(v312,R.bin("+",v312,R.num("1")))
end
R.call(P["push_back"],R.get(v296,R.num("5")),R.list("name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v297,v299,R.bin("-",v312,R.num("1")))))
R.set(v296,R.num("1"),v312)
do return R["None"] end
end
local v313 = ""
if R.bin("<=",R.bin("+",v299,R.num("2")),v298) then
v313 = R.assign(v313,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v297,v299,R.bin("+",v299,R.num("2"))))
end
if R.bin("==",v313,"...") then
R.call(P["push_back"],R.get(v296,R.num("5")),R.list("op",v313))
R.set(v296,R.num("1"),R.bin("+",v299,R.num("3")))
do return R["None"] end
end
local v314 = ""
if R.bin("<=",R.bin("+",v299,R.num("1")),v298) then
v314 = R.assign(v314,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v297,v299,R.bin("+",v299,R.num("1"))))
end
if ((((((((((((((R.bin("==",v314,":=") or R.bin("==",v314,"=>")) or R.bin("==",v314,"==")) or R.bin("==",v314,"!=")) or R.bin("==",v314,">=")) or R.bin("==",v314,"<=")) or R.bin("==",v314,"&&")) or R.bin("==",v314,"||")) or R.bin("==",v314,"->")) or R.bin("==",v314,"<-")) or R.bin("==",v314,"..")) or R.bin("==",v314,"**")) or R.bin("==",v314,"<>")) or R.bin("==",v314,"::")) or R.bin("==",v314,"\\\\")) then
R.call(P["push_back"],R.get(v296,R.num("5")),R.list("op",v314))
R.set(v296,R.num("1"),R.bin("+",v299,R.num("2")))
do return R["None"] end
end
local v315 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v297,v299,v299)
if ((R.bin("==",v315,"(") or R.bin("==",v315,"[")) or R.bin("==",v315,"{")) then
R.set(v296,R.num("4"),R.bin("+",R.get(v296,R.num("4")),R.num("1")))
elseif ((R.bin("==",v315,")") or R.bin("==",v315,"]")) or R.bin("==",v315,"}")) then
R.set(v296,R.num("4"),R.bin("-",R.get(v296,R.num("4")),R.num("1")))
end
R.call(P["push_back"],R.get(v296,R.num("5")),R.list("op",v315))
R.set(v296,R.num("1"),R.bin("+",v299,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for scan_one") end)
v271["scan_one"] = v295
local v316
v316 = R.fn("lex",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v317 = R.patternArg(A,K,0,"src")

do
v317 = R.assign(v317,R.call(v1["expand_macros"],v317))
local v318 = R.list(v317,R.num("1"),R.call(P["len"],v317),true,R.num("0"),R.list(),R.list(R.num("0")))
while R.bin("<=",R.get(v318,R.num("1")),R.get(v318,R.num("2"))) do
local v319 = R.call(v284,v318)
if (v319 and R.bin("<=",R.get(v318,R.num("1")),R.get(v318,R.num("2")))) then
R.call(v295,v318)
end
end
local v320 = R.get(v318,R.num("5"))
if (R.bin("==",R.call(P["len"],v320),R.num("0")) or R.bin("!=",R.get(R.get(v320,R.bin("-",R.call(P["len"],v320),R.num("1"))),R.num("0")),"nl")) then
R.call(P["push_back"],v320,R.list("nl","\n"))
end
local v321 = R.get(v318,R.num("6"))
while R.bin(">",R.call(P["len"],v321),R.num("1")) do
R.call(P["remove"],v321,R.bin("-",R.call(P["len"],v321),R.num("1")))
R.call(P["push_back"],v320,R.list("dedent",""))
end
R.call(P["push_back"],v320,R.list("eof",""))
do return v320 end

end
return R.None
end end
error("no matching clause for lex") end)
v271["lex"] = v316
end
local v322 = {__module=true}
do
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
v323 = R.fn("fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v373 = R.patternArg(A,K,0,"msg")

do
R.call(R["print"],R.bin("+","simpc: ",v373))
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for fail") end)
v322["fail"] = v323
v324 = R.fn("tk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v374 = R.patternArg(A,K,0,"ps")

do
local v375 = R.get(v374,R.num("0"))
local v376 = R.get(v374,R.num("1"))
if R.bin("<",v376,R.call(P["len"],v375)) then
do return R.get(v375,v376) end
end
do return R.list("eof","") end

end
return R.None
end end
error("no matching clause for tk") end)
v322["tk"] = v324
v325 = R.fn("tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v377 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v324,v377),R.num("1")) end

end
return R.None
end end
error("no matching clause for tt") end)
v322["tt"] = v325
v326 = R.fn("tk_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v378 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v324,v378),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk_kind") end)
v322["tk_kind"] = v326
v327 = R.fn("next_tt",function(...) local A,K=R.args(...)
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
v322["next_tt"] = v327
v328 = R.fn("tok_at",function(...) local A,K=R.args(...)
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
do return R.list("eof","") end

end
return R.None
end end
error("no matching clause for tok_at") end)
v322["tok_at"] = v328
v329 = R.fn("adv",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v386 = R.patternArg(A,K,0,"ps")

do
R.set(v386,R.num("1"),R.bin("+",R.get(v386,R.num("1")),R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for adv") end)
v322["adv"] = v329
v330 = R.fn("eat",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v387 = R.patternArg(A,K,0,"ps")
local v388 = R.patternArg(A,K,1,"text")

do
if R.bin("==",R.call(v325,v387),v388) then
R.call(v329,v387)
do return true end
end
do return false end

end
return R.None
end end
error("no matching clause for eat") end)
v322["eat"] = v330
v331 = R.fn("need",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v389 = R.patternArg(A,K,0,"ps")
local v390 = R.patternArg(A,K,1,"text")

do
if (not R.call(v330,v389,v390)) then
R.call(v323,R.bin("+",R.bin("+",R.bin("+","expected ",v390)," got "),R.call(v325,v389)))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for need") end)
v322["need"] = v331
v332 = R.fn("need_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v391 = R.patternArg(A,K,0,"ps")
local v392 = R.patternArg(A,K,1,"kind")

do
if R.bin("!=",R.call(v326,v391),v392) then
R.call(v323,R.bin("+",R.bin("+",R.bin("+","expected ",v392)," token got "),R.call(v326,v391)))
end
R.call(v329,v391)
do return R["None"] end

end
return R.None
end end
error("no matching clause for need_kind") end)
v322["need_kind"] = v332
v333 = R.fn("end_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v393 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v326,v393),"nl") then
R.call(v329,v393)
elseif (R.bin(">",R.call(P["len"],v393),R.num("2")) and R.get(v393,R.num("2"))) then
R.set(v393,R.num("2"),false)
else
R.call(v332,v393,"nl")
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for end_statement") end)
v322["end_statement"] = v333
v334 = R.fn("trim_doc",function(...) local A,K=R.args(...)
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
v322["trim_doc"] = v334
v335 = R.fn("pending_doc",function(...) local A,K=R.args(...)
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
v322["pending_doc"] = v335
v336 = R.fn("set_pending_doc",function(...) local A,K=R.args(...)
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
v322["set_pending_doc"] = v336
v337 = R.fn("clear_pending_doc",function(...) local A,K=R.args(...)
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
v322["clear_pending_doc"] = v337
v338 = R.fn("prec",function(...) local A,K=R.args(...)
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
v322["prec"] = v338
v339 = R.fn("parse_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v402 = R.patternArg(A,K,0,"ps")

do
local v403 = R.list()
while R.bin("!=",R.call(v326,v402),"eof") do
if R.bin("==",R.call(v326,v402),"nl") then
R.call(v329,v402)
elseif R.bin("==",R.call(v326,v402),"doc") then
R.call(v336,v402,R.call(v334,R.get(R.call(v324,v402),R.num("1"))))
R.call(v329,v402)
else
R.call(P["push_back"],v403,R.call(v361,v402))
R.call(v337,v402)
end
end
do return v403 end

end
return R.None
end end
error("no matching clause for parse_program") end)
v322["parse_program"] = v339
v340 = R.fn("parse_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v404 = R.patternArg(A,K,0,"ps")

do
R.call(v332,v404,"nl")
R.call(v332,v404,"indent")
local v405 = R.list()
while (R.bin("!=",R.call(v326,v404),"dedent") and R.bin("!=",R.call(v326,v404),"eof")) do
if R.bin("==",R.call(v326,v404),"nl") then
R.call(v329,v404)
elseif R.bin("==",R.call(v326,v404),"doc") then
R.call(v336,v404,R.call(v334,R.get(R.call(v324,v404),R.num("1"))))
R.call(v329,v404)
else
R.call(P["push_back"],v405,R.call(v361,v404))
R.call(v337,v404)
end
end
R.call(v332,v404,"dedent")
do return v405 end

end
return R.None
end end
error("no matching clause for parse_block") end)
v322["parse_block"] = v340
v341 = R.fn("parse_if",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v406 = R.patternArg(A,K,0,"ps")

do
R.call(v329,v406)
local v407 = R.list()
local v408 = R.call(v362,v406)
R.call(v331,v406,":")
local v409 = R.call(v340,v406)
R.call(P["push_back"],v407,R.list(v408,v409))
while R.bin("==",R.call(v325,v406),"elif") do
R.call(v329,v406)
local v410 = R.call(v362,v406)
R.call(v331,v406,":")
local v411 = R.call(v340,v406)
R.call(P["push_back"],v407,R.list(v410,v411))
end
local v412 = R.list()
if R.bin("==",R.call(v325,v406),"else") then
R.call(v329,v406)
R.call(v331,v406,":")
v412 = R.assign(v412,R.call(v340,v406))
end
do return R.list("if",v407,v412) end

end
return R.None
end end
error("no matching clause for parse_if") end)
v322["parse_if"] = v341
v342 = R.fn("parse_while",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v413 = R.patternArg(A,K,0,"ps")

do
R.call(v329,v413)
local v414 = R.call(v362,v413)
R.call(v331,v413,":")
local v415 = R.call(v340,v413)
do return R.list("while",v414,v415) end

end
return R.None
end end
error("no matching clause for parse_while") end)
v322["parse_while"] = v342
v343 = R.fn("parse_pattern_multi",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v416 = R.patternArg(A,K,0,"ps")

do
local v417 = R.call(v346,v416)
if (not R.call(v330,v416,",")) then
do return v417 end
end
local v418 = R.list(v417)
while true do
R.call(P["push_back"],v418,R.call(v346,v416))
if (not R.call(v330,v416,",")) then
break
end
end
do return R.list("ptuple",v418) end

end
return R.None
end end
error("no matching clause for parse_pattern_multi") end)
v322["parse_pattern_multi"] = v343
v344 = R.fn("parse_for",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v419 = R.patternArg(A,K,0,"ps")
local v420 = R.patternArg(A,K,1,"kind")

do
R.call(v329,v419)
local v421 = R.call(v343,v419)
R.call(v331,v419,"in")
local v422 = R.call(v362,v419)
R.call(v331,v419,":")
local v423 = R.call(v340,v419)
if R.bin("==",v420,"efor") then
do return R.list("for",v421,v422,v423,true) end
end
do return R.list("for",v421,v422,v423,false) end

end
return R.None
end end
error("no matching clause for parse_for") end)
v322["parse_for"] = v344
v345 = R.fn("parse_map_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","typ"},false,false) then
local v424 = R.patternArg(A,K,0,"ps")
local v425 = R.patternArg(A,K,1,"typ")

do
local v426 = R.list()
local v427 = R.list()
if (not R.call(v330,v424,"}")) then
while true do
local v428 = R.call(v324,v424)
local v429 = R.get(v428,R.num("0"))
local v430 = R.get(v428,R.num("1"))
if R.bin("==",v429,"atom") then
R.call(v329,v424)
local v431 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v430,R.num("2"),R.call(P["len"],v430))
R.call(P["push_back"],v426,R.list("atom",v431))
if R.call(v330,v424,":") then
R.call(P["push_back"],v427,R.call(v346,v424))
else
R.call(P["push_back"],v427,R.list("pvar",v431))
end
elseif R.bin("==",v429,"str") then
R.call(v329,v424)
R.call(P["push_back"],v426,R.list("str",v430))
R.call(v331,v424,":")
R.call(P["push_back"],v427,R.call(v346,v424))
elseif R.bin("==",v430,"[") then
R.call(v329,v424)
local v432 = R.call(v362,v424)
R.call(v331,v424,"]")
R.call(v331,v424,":")
R.call(P["push_back"],v426,v432)
R.call(P["push_back"],v427,R.call(v346,v424))
elseif R.bin("==",v429,"name") then
R.call(v329,v424)
R.call(P["push_back"],v426,R.list("atom",v430))
if R.call(v330,v424,":") then
R.call(P["push_back"],v427,R.call(v346,v424))
else
R.call(P["push_back"],v427,R.list("pvar",v430))
end
else
R.call(v323,R.bin("+","bad map pattern key ",v430))
break
end
if (not R.call(v330,v424,",")) then
R.call(v331,v424,"}")
break
end
end
end
do return R.list("pmap",v425,v426,v427) end

end
return R.None
end end
error("no matching clause for parse_map_pattern") end)
v322["parse_map_pattern"] = v345
v346 = R.fn("parse_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v433 = R.patternArg(A,K,0,"ps")

do
local v434 = R.call(v324,v433)
local v435 = R.get(v434,R.num("0"))
local v436 = R.get(v434,R.num("1"))
if R.bin("==",v436,"{") then
R.call(v329,v433)
do return R.call(v345,v433,"") end
end
if ((R.bin("==",v435,"name") and R.bin("==",R.call(v327,v433),"%")) and R.bin("==",R.get(R.call(v328,v433,R.num("2")),R.num("1")),"{")) then
R.call(v329,v433)
R.call(v329,v433)
R.call(v329,v433)
do return R.call(v345,v433,v436) end
end
if R.bin("==",v436,"_") then
R.call(v329,v433)
do return R.list("pwild") end
end
if R.bin("==",v435,"num") then
R.call(v329,v433)
do return R.list("plit",R.list("num",v436)) end
end
if R.bin("==",v436,"^") then
R.call(v329,v433)
local v437 = R.call(v325,v433)
R.call(v329,v433)
do return R.list("plit",R.list("var",v437)) end
end
if R.bin("==",v436,"$") then
R.call(v329,v433)
local v438 = R.call(v325,v433)
R.call(v329,v433)
do return R.list("plit",R.list("var",v438)) end
end
if ((R.bin("==",v435,"name") and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v436,R.num("1"),R.num("1")),"$")) and R.bin(">",R.call(P["len"],v436),R.num("1"))) then
R.call(v329,v433)
do return R.list("plit",R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v436,R.num("2"),R.call(P["len"],v436)))) end
end
if R.bin("==",v435,"str") then
R.call(v329,v433)
if ((R.bin("==",R.call(v325,v433),"<>") or R.bin("==",R.call(v325,v433),"+")) or R.bin("==",R.call(v325,v433),"..")) then
R.call(v329,v433)
do return R.list("pprefix",R.list("str",v436),R.call(v346,v433)) end
end
do return R.list("plit",R.list("str",v436)) end
end
if R.bin("==",v435,"atom") then
R.call(v329,v433)
local v439 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v436,R.num("2"),R.call(P["len"],v436))
do return R.list("plit",R.list("atom",v439)) end
end
if (R.bin("==",v436,"true") or R.bin("==",v436,"false")) then
R.call(v329,v433)
do return R.list("plit",R.list("bool",v436)) end
end
if R.bin("==",v436,"None") then
R.call(v329,v433)
do return R.list("plit",R.list("none")) end
end
if R.bin("==",v436,"[") then
R.call(v329,v433)
local v440 = R.list()
local v441 = R.list()
if (not R.call(v330,v433,"]")) then
while true do
R.call(P["push_back"],v440,R.call(v346,v433))
if R.call(v330,v433,"|") then
v441 = R.assign(v441,R.list(R.call(v346,v433)))
R.call(v331,v433,"]")
break
end
if (not R.call(v330,v433,",")) then
R.call(v331,v433,"]")
break
end
end
end
do return R.list("plist",v440,v441) end
end
if R.bin("==",v436,"(") then
R.call(v329,v433)
local v442 = R.list()
if (not R.call(v330,v433,")")) then
while true do
R.call(P["push_back"],v442,R.call(v346,v433))
if (not R.call(v330,v433,",")) then
R.call(v331,v433,")")
break
end
end
end
do return R.list("ptuple",v442) end
end
if R.bin("==",v435,"name") then
R.call(v329,v433)
if R.bin("==",R.call(v325,v433),"(") then
R.call(v329,v433)
local v443 = R.list()
if (not R.call(v330,v433,")")) then
while true do
R.call(P["push_back"],v443,R.call(v346,v433))
if (not R.call(v330,v433,",")) then
R.call(v331,v433,")")
break
end
end
end
do return R.list("ptag",v436,v443) end
end
do return R.list("pvar",v436) end
end
R.call(v323,R.bin("+","bad pattern token ",v436))
do return R.list("pwild") end

end
return R.None
end end
error("no matching clause for parse_pattern") end)
v322["parse_pattern"] = v346
v347 = R.fn("read_annotation",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","mode"},false,false) then
local v444 = R.patternArg(A,K,0,"ps")
local v445 = R.patternArg(A,K,1,"mode")

do
local v446 = R.list()
local v447 = R.num("0")
while true do
local v448 = R.call(v324,v444)
local v449 = R.get(v448,R.num("0"))
local v450 = R.get(v448,R.num("1"))
if (((R.bin("==",v449,"eof") or R.bin("==",v449,"nl")) or R.bin("==",v449,"indent")) or R.bin("==",v449,"dedent")) then
break
end
if R.bin("==",v447,R.num("0")) then
if (R.bin("==",v445,"param") and ((R.bin("==",v450,",") or R.bin("==",v450,")")) or R.bin("==",v450,"\\\\"))) then
break
end
if (R.bin("==",v445,"closure_param") and ((R.bin("==",v450,",") or R.bin("==",v450,"|")) or R.bin("==",v450,")"))) then
break
end
if (R.bin("==",v445,"return") and (R.bin("==",v450,"=") or R.bin("==",v450,"when"))) then
break
end
if (R.bin("==",v445,"decl") and (R.bin("==",v450,"=") or R.bin("==",v450,":="))) then
break
end
end
if ((R.bin("==",v450,"(") or R.bin("==",v450,"[")) or R.bin("==",v450,"{")) then
v447 = R.assign(v447,R.bin("+",v447,R.num("1")))
elseif ((R.bin("==",v450,")") or R.bin("==",v450,"]")) or R.bin("==",v450,"}")) then
v447 = R.assign(v447,R.bin("-",v447,R.num("1")))
end
R.call(P["push_back"],v446,v450)
R.call(v329,v444)
end
do return v446 end

end
return R.None
end end
error("no matching clause for read_annotation") end)
v322["read_annotation"] = v347
v348 = R.fn("parse_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","closing"},false,false) then
local v451 = R.patternArg(A,K,0,"ps")
local v452 = R.patternArg(A,K,1,"closing")

do
R.call(v331,v451,"(")
local v453 = R.list()
local v454 = R.list()
local v455 = R.list()
local v456 = R.list()
local v457 = R.num("0")
if (not R.call(v330,v451,")")) then
while true do
if (R.bin("==",R.call(v325,v451),"*") or R.bin("==",R.call(v325,v451),"**")) then
local v458 = R.call(v325,v451)
R.call(v329,v451)
local v459 = R.call(v346,v451)
if R.call(v330,v451,":") then
v459 = R.assign(v459,R.list("pann",v459,R.call(v347,v451,"param")))
end
if R.bin("==",v458,"**") then
v456 = R.assign(v456,v459)
else
v455 = R.assign(v455,v459)
end
else
R.call(P["push_back"],v453,R.call(v346,v451))
R.call(P["push_back"],v454,R.list())
if R.call(v330,v451,":") then
local v460 = R.call(v347,v451,"param")
local v461 = v457
while R.bin("<",v461,R.call(P["len"],v453)) do
R.set(v453,v461,R.list("pann",R.get(v453,v461),v460))
v461 = R.assign(v461,R.bin("+",v461,R.num("1")))
end
v457 = R.assign(v457,R.call(P["len"],v453))
end
if R.call(v330,v451,"\\\\") then
R.set(v454,R.bin("-",R.call(P["len"],v454),R.num("1")),R.list(R.call(v362,v451)))
end
end
if (not R.call(v330,v451,",")) then
R.call(v331,v451,v452)
break
end
end
end
do return R.list(v453,v454,v455,v456) end

end
return R.None
end end
error("no matching clause for parse_params") end)
v322["parse_params"] = v348
v349 = R.fn("parse_closure_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v462 = R.patternArg(A,K,0,"ps")

do
local v463 = R.list()
local v464 = R.list()
local v465 = R.list()
if R.bin("==",R.call(v325,v462),"|") then
R.call(v329,v462)
do return R.list(v463,v464,v465) end
end
while true do
if (R.bin("==",R.call(v325,v462),"*") or R.bin("==",R.call(v325,v462),"**")) then
local v466 = R.call(v325,v462)
R.call(v329,v462)
local v467 = R.call(v346,v462)
if R.bin("==",v466,"**") then
v465 = R.assign(v465,v467)
else
v464 = R.assign(v464,v467)
end
else
local v468 = R.call(v346,v462)
if R.call(v330,v462,":") then
v468 = R.assign(v468,R.list("pann",v468,R.call(v347,v462,"closure_param")))
end
R.call(P["push_back"],v463,v468)
end
if (not R.call(v330,v462,",")) then
R.call(v331,v462,"|")
break
end
end
do return R.list(v463,v464,v465) end

end
return R.None
end end
error("no matching clause for parse_closure_params") end)
v322["parse_closure_params"] = v349
v350 = R.fn("parse_clause_generics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v469 = R.patternArg(A,K,0,"ps")

do
local v470 = R.list()
while R.bin("==",R.call(v325,v469),"'") do
R.call(v329,v469)
local v471 = R.call(v325,v469)
R.call(v329,v469)
R.call(P["push_back"],v470,R.bin("+","'",v471))
end
do return v470 end

end
return R.None
end end
error("no matching clause for parse_clause_generics") end)
v322["parse_clause_generics"] = v350
v351 = R.fn("parse_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","decorators","doc"},false,false) then
local v472 = R.patternArg(A,K,0,"ps")
local v473 = R.patternArg(A,K,1,"decorators")
local v474 = R.patternArg(A,K,2,"doc")

do
local v475 = R.call(v325,v472)
R.call(v329,v472)
local v476 = R.call(v325,v472)
R.call(v329,v472)
local v477 = R.list()
while true do
local v478 = R.call(v350,v472)
if R.bin("!=",R.call(v325,v472),"(") then
R.call(v323,"expected function parameters")
break
end
local v479 = R.call(v348,v472,")")
local v480 = R.get(v479,R.num("0"))
local v481 = R.get(v479,R.num("1"))
local v482 = R.get(v479,R.num("2"))
local v483 = R.get(v479,R.num("3"))
local v484 = R.list()
if R.call(v330,v472,":") then
v484 = R.assign(v484,R.call(v347,v472,"return"))
end
local v485 = R.list()
if R.call(v330,v472,"when") then
v485 = R.assign(v485,R.list(R.call(v362,v472)))
end
R.call(v331,v472,"=")
local v486 = R.call(v340,v472)
R.call(P["push_back"],v477,R.list(v480,v481,v485,v486,v484,v478,v482,v483))
if (((R.bin("==",R.call(v325,v472),"fun") or R.bin("==",R.call(v325,v472),"op")) and R.bin("==",R.call(v325,v472),v475)) and R.bin("==",R.call(v327,v472),v476)) then
R.call(v329,v472)
R.call(v329,v472)
else
break
end
end
do return R.list(v475,v476,v477,v473,v474) end

end
return R.None
end end
error("no matching clause for parse_function") end)
v322["parse_function"] = v351
v352 = R.fn("parse_typedef",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v487 = R.patternArg(A,K,0,"ps")

do
R.call(v329,v487)
local v488 = R.call(v325,v487)
R.call(v329,v487)
local v489 = R.list()
while R.bin("==",R.call(v325,v487),"'") do
R.call(v329,v487)
R.call(P["push_back"],v489,R.bin("+","'",R.call(v325,v487)))
R.call(v329,v487)
end
R.call(v331,v487,"=")
local v490 = R.call(v347,v487,"typedef")
R.call(v333,v487)
do return R.list("typedef",v488,v489,v490) end

end
return R.None
end end
error("no matching clause for parse_typedef") end)
v322["parse_typedef"] = v352
v353 = R.fn("parse_use",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v491 = R.patternArg(A,K,0,"ps")

do
R.call(v329,v491)
local v492 = R.list(R.list("name",R.call(v325,v491)))
R.call(v329,v491)
while true do
if R.bin("==",R.call(v325,v491),"...") then
R.call(v329,v491)
R.call(P["push_back"],v492,R.list("all"))
break
end
if (not R.call(v330,v491,".")) then
break
end
if R.bin("==",R.call(v325,v491),"...") then
R.call(v329,v491)
R.call(P["push_back"],v492,R.list("all"))
break
end
if R.call(v330,v491,"{") then
local v493 = R.list()
if (not R.call(v330,v491,"}")) then
while true do
R.call(P["push_back"],v493,R.call(v325,v491))
R.call(v329,v491)
if (not R.call(v330,v491,",")) then
R.call(v331,v491,"}")
break
end
end
end
R.call(P["push_back"],v492,R.list("group",v493))
break
end
R.call(P["push_back"],v492,R.list("name",R.call(v325,v491)))
R.call(v329,v491)
end
R.call(v333,v491)
do return R.list("use",v492) end

end
return R.None
end end
error("no matching clause for parse_use") end)
v322["parse_use"] = v353
v354 = R.fn("parse_mod",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v494 = R.patternArg(A,K,0,"ps")

do
R.call(v329,v494)
local v495 = R.call(v325,v494)
R.call(v329,v494)
R.call(v331,v494,":")
local v496 = R.call(v340,v494)
do return R.list("mod",v495,v496) end

end
return R.None
end end
error("no matching clause for parse_mod") end)
v322["parse_mod"] = v354
v355 = R.fn("label_active",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","name"},false,false) then
local v497 = R.patternArg(A,K,0,"ps")
local v498 = R.patternArg(A,K,1,"name")

do
if R.bin("<",R.call(P["len"],v497),R.num("4")) then
do return false end
end
for v499 in R.iter(R.get(v497,R.num("3"))) do
if true then
local v500 = v499

if R.bin("==",v500,v498) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_active") end)
v322["label_active"] = v355
v356 = R.fn("scan_top_assign",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","want"},false,false) then
local v501 = R.patternArg(A,K,0,"ps")
local v502 = R.patternArg(A,K,1,"want")

do
local v503 = R.get(v501,R.num("0"))
local v504 = R.get(v501,R.num("1"))
local v505 = R.num("0")
while R.bin("<",v504,R.call(P["len"],v503)) do
local v506 = R.get(v503,v504)
local v507 = R.get(v506,R.num("0"))
local v508 = R.get(v506,R.num("1"))
if (((R.bin("==",v507,"nl") or R.bin("==",v507,"eof")) or R.bin("==",v507,"indent")) or R.bin("==",v507,"dedent")) then
do return false end
end
if (R.bin("==",v505,R.num("0")) and R.bin("==",v508,v502)) then
do return true end
end
if ((R.bin("==",v508,"(") or R.bin("==",v508,"[")) or R.bin("==",v508,"{")) then
v505 = R.assign(v505,R.bin("+",v505,R.num("1")))
elseif ((R.bin("==",v508,")") or R.bin("==",v508,"]")) or R.bin("==",v508,"}")) then
v505 = R.assign(v505,R.bin("-",v505,R.num("1")))
end
v504 = R.assign(v504,R.bin("+",v504,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_top_assign") end)
v322["scan_top_assign"] = v356
v357 = R.fn("parse_arg_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v509 = R.patternArg(A,K,0,"ps")

do
local v510 = R.list()
if R.call(v330,v509,")") then
do return v510 end
end
while true do
if R.call(v330,v509,"*") then
R.call(P["push_back"],v510,R.list("spread",R.call(v362,v509)))
elseif R.call(v330,v509,"**") then
R.call(P["push_back"],v510,R.list("kwspread",R.call(v362,v509)))
elseif (R.bin("==",R.call(v326,v509),"name") and R.bin("==",R.call(v327,v509),"=")) then
local v511 = R.call(v325,v509)
R.call(v329,v509)
R.call(v329,v509)
R.call(P["push_back"],v510,R.list("named",v511,R.call(v362,v509)))
else
R.call(P["push_back"],v510,R.call(v362,v509))
end
if R.call(v330,v509,",") then
if R.call(v330,v509,")") then
break
end
else
R.call(v331,v509,")")
break
end
end
do return v510 end

end
return R.None
end end
error("no matching clause for parse_arg_list") end)
v322["parse_arg_list"] = v357
v358 = R.fn("parse_decorator_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v512 = R.patternArg(A,K,0,"ps")

do
local v513 = R.call(v324,v512)
R.call(v329,v512)
local v514 = R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.get(v513,R.num("1")),R.num("2"),R.call(P["len"],R.get(v513,R.num("1")))))
if R.bin("==",R.call(v325,v512),"(") then
R.call(v329,v512)
v514 = R.assign(v514,R.list("call",v514,R.call(v357,v512)))
end
do return v514 end

end
return R.None
end end
error("no matching clause for parse_decorator_expr") end)
v322["parse_decorator_expr"] = v358
v359 = R.fn("scan_send",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v515 = R.patternArg(A,K,0,"ps")

do
local v516 = R.get(v515,R.num("0"))
local v517 = R.get(v515,R.num("1"))
local v518 = R.num("0")
local v519 = true
while R.bin("<",v517,R.call(P["len"],v516)) do
local v520 = R.get(v516,v517)
local v521 = R.get(v520,R.num("0"))
local v522 = R.get(v520,R.num("1"))
if (((R.bin("==",v521,"nl") or R.bin("==",v521,"eof")) or R.bin("==",v521,"indent")) or R.bin("==",v521,"dedent")) then
do return false end
end
if R.bin("==",v518,R.num("0")) then
if (R.bin("==",v522,":=") or R.bin("==",v522,"=")) then
do return false end
end
if R.bin("==",v522,"<-") then
if v519 then
do return false end
end
local v523 = R.get(R.get(v516,R.bin("-",v517,R.num("1"))),R.num("1"))
if ((R.bin("!=",R.call(v338,v523),R.num("0")) or R.bin("==",v523,"not")) or R.bin("==",v523,"!")) then
do local unused = R["None"] end
else
do return true end
end
end
end
if ((R.bin("==",v522,"(") or R.bin("==",v522,"[")) or R.bin("==",v522,"{")) then
v518 = R.assign(v518,R.bin("+",v518,R.num("1")))
elseif ((R.bin("==",v522,")") or R.bin("==",v522,"]")) or R.bin("==",v522,"}")) then
v518 = R.assign(v518,R.bin("-",v518,R.num("1")))
end
v519 = R.assign(v519,false)
v517 = R.assign(v517,R.bin("+",v517,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_send") end)
v322["scan_send"] = v359
v360 = R.fn("parse_select",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v524 = R.patternArg(A,K,0,"ps")

do
R.call(v329,v524)
R.call(v331,v524,":")
R.call(v332,v524,"nl")
R.call(v332,v524,"indent")
local v525 = R.list()
while (R.bin("!=",R.call(v326,v524),"dedent") and R.bin("!=",R.call(v326,v524),"eof")) do
if R.bin("==",R.call(v326,v524),"nl") then
R.call(v329,v524)
elseif R.bin("==",R.call(v325,v524),"default") then
R.call(v329,v524)
R.call(v331,v524,":")
local v526 = R.call(v340,v524)
R.call(P["push_back"],v525,R.list("default",v526))
else
R.call(v331,v524,"case")
if (R.bin("==",R.call(v326,v524),"name") and R.bin("==",R.call(v327,v524),":=")) then
local v527 = R.call(v325,v524)
R.call(v329,v524)
R.call(v329,v524)
local v528 = R.call(v362,v524)
R.call(v331,v524,":")
local v529 = R.call(v340,v524)
R.call(P["push_back"],v525,R.list("recv",v527,R.get(v528,R.num("1")),v529))
else
local v530 = R.call(v362,v524)
if R.bin("==",R.call(v325,v524),"<-") then
R.call(v329,v524)
local v531 = R.call(v362,v524)
R.call(v331,v524,":")
local v532 = R.call(v340,v524)
R.call(P["push_back"],v525,R.list("send",v530,v531,v532))
else
R.call(v331,v524,":")
local v533 = R.call(v340,v524)
if R.bin("==",R.get(v530,R.num("0")),"receive") then
R.call(P["push_back"],v525,R.list("recv","",R.get(v530,R.num("1")),v533))
else
R.call(v323,"invalid select case")
end
end
end
end
end
R.call(v332,v524,"dedent")
do return R.list("select",v525) end

end
return R.None
end end
error("no matching clause for parse_select") end)
v322["parse_select"] = v360
v361 = R.fn("parse_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v534 = R.patternArg(A,K,0,"ps")

do
local v535 = R.call(v324,v534)
local v536 = R.get(v535,R.num("1"))
local v537 = R.call(v335,v534)
local v538 = R.list()
if ((R.bin("==",R.get(v535,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v536),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v536,R.num("1"),R.num("1")),"@")) then
while ((R.bin("==",R.call(v326,v534),"atom") and R.bin(">",R.call(P["len"],R.call(v325,v534)),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.call(v325,v534),R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v538,R.call(v358,v534))
if R.call(v330,v534,";") then
do local unused = R["None"] end
end
while R.bin("==",R.call(v326,v534),"nl") do
R.call(v329,v534)
end
end
if (R.bin("==",R.call(v325,v534),"fun") or R.bin("==",R.call(v325,v534),"op")) then
do return R.call(v351,v534,v538,v537) end
end
if (R.bin("==",R.call(v326,v534),"name") and R.bin("==",R.call(v327,v534),":=")) then
local v539 = R.call(v325,v534)
R.call(v329,v534)
R.call(v329,v534)
local v540 = R.call(v362,v534)
R.call(v333,v534)
do return R.list("decl",v539,R.list("decorate",v538,v540)) end
end
R.call(v323,"expected function or declaration after decorator")
end
if R.bin("==",v536,"use") then
do return R.call(v353,v534) end
end
if R.bin("==",v536,"typedef") then
do return R.call(v352,v534) end
end
if R.bin("==",v536,"select") then
do return R.call(v360,v534) end
end
if R.bin("==",v536,"mod") then
do return R.call(v354,v534) end
end
if (R.bin("==",v536,"fun") or R.bin("==",v536,"op")) then
do return R.call(v351,v534,v538,v537) end
end
if R.bin("==",v536,"yield") then
R.call(v329,v534)
if R.bin("==",R.call(v326,v534),"nl") then
R.call(v332,v534,"nl")
do return R.list("yield",R.list("none")) end
end
local v541 = R.call(v362,v534)
R.call(v333,v534)
do return R.list("yield",v541) end
end
if R.bin("==",v536,"go") then
R.call(v329,v534)
local v542 = R.call(v362,v534)
R.call(v333,v534)
do return R.list("go",v542) end
end
if (((R.bin("==",R.get(v535,R.num("0")),"name") or R.bin("==",v536,"block")) and R.bin("==",R.call(v327,v534),":")) and R.bin("==",R.get(R.call(v328,v534,R.num("2")),R.num("0")),"nl")) then
local v543 = v536
R.call(v329,v534)
R.call(v329,v534)
if R.bin("<",R.call(P["len"],v534),R.num("4")) then
R.call(P["push_back"],v534,R.list())
end
R.call(P["push_back"],R.get(v534,R.num("3")),v543)
local v544 = R.call(v340,v534)
R.call(P["remove"],R.get(v534,R.num("3")),R.bin("-",R.call(P["len"],R.get(v534,R.num("3"))),R.num("1")))
do return R.list("labeled",v543,v544) end
end
if R.bin("==",v536,"if") then
do return R.call(v341,v534) end
end
if R.bin("==",v536,"while") then
do return R.call(v342,v534) end
end
if (R.bin("==",v536,"for") or R.bin("==",v536,"efor")) then
do return R.call(v344,v534,v536) end
end
if R.bin("==",v536,"return") then
R.call(v329,v534)
if R.bin("==",R.call(v326,v534),"nl") then
R.call(v332,v534,"nl")
do return R.list("return",R.list("none")) end
end
local v545 = R.call(v362,v534)
R.call(v333,v534)
do return R.list("return",v545) end
end
if R.bin("==",v536,"break") then
R.call(v329,v534)
if R.bin("==",R.call(v326,v534),"nl") then
R.call(v332,v534,"nl")
do return R.list("break") end
end
local v546 = R.call(v324,v534)
if ((R.bin("==",R.get(v546,R.num("0")),"name") and R.bin("==",R.get(R.call(v328,v534,R.num("1")),R.num("0")),"nl")) and R.call(v355,v534,R.get(v546,R.num("1")))) then
R.call(v329,v534)
R.call(v333,v534)
do return R.list("break_label",R.get(v546,R.num("1"))) end
end
local v547 = R.call(v362,v534)
R.call(v333,v534)
do return R.list("break_value",v547) end
end
if (R.bin("==",R.get(v535,R.num("0")),"name") and R.bin("==",R.call(v327,v534),":=")) then
R.call(v329,v534)
R.call(v329,v534)
local v548 = R.call(v362,v534)
R.call(v333,v534)
do return R.list("decl",v536,v548) end
end
if R.call(v359,v534) then
local v549 = R.call(v362,v534)
R.call(v331,v534,"<-")
local v550 = R.call(v362,v534)
R.call(v333,v534)
do return R.list("send",v549,v550) end
end
if (R.bin("==",R.get(v535,R.num("0")),"name") and R.bin("==",R.call(v327,v534),":")) then
R.call(v329,v534)
R.call(v329,v534)
local v551 = R.call(v347,v534,"decl")
if R.bin("==",R.call(P["len"],v551),R.num("0")) then
R.call(v323,"empty type annotation")
end
if ((not R.call(v330,v534,"=")) and (not R.call(v330,v534,":="))) then
R.call(v323,"expected = after type annotation")
end
local v552 = R.call(v362,v534)
if ((R.bin(">",R.call(P["len"],v551),R.num("0")) and R.bin("==",R.get(v552,R.num("0")),"maplit")) and R.bin("==",R.get(v552,R.num("1")),"")) then
R.set(v552,R.num("1"),R.get(v551,R.num("0")))
end
R.call(v333,v534)
do return R.list("decl_typed",v536,v551,v552) end
end
if R.call(v356,v534,":=") then
local v553 = R.call(v343,v534)
R.call(v331,v534,":=")
local v554 = R.call(v362,v534)
R.call(v333,v534)
do return R.list("destructure",v553,v554) end
end
local v555 = R.call(v362,v534)
if R.bin("==",R.call(v325,v534),"=") then
R.call(v329,v534)
local v556 = R.call(v362,v534)
R.call(v333,v534)
do return R.list("assign",v555,v556) end
end
R.call(v333,v534)
do return R.list("expr",v555) end

end
return R.None
end end
error("no matching clause for parse_statement") end)
v322["parse_statement"] = v361
v362 = R.fn("parse_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v557 = R.patternArg(A,K,0,"ps")

do
do return R.call(v363,v557,R.num("1")) end

end
return R.None
end end
error("no matching clause for parse_expr") end)
v322["parse_expr"] = v362
v363 = R.fn("parse_binary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","minp"},false,false) then
local v558 = R.patternArg(A,K,0,"ps")
local v559 = R.patternArg(A,K,1,"minp")

do
local v560 = R.call(v364,v558)
while true do
local v561 = R.call(v325,v558)
local v562 = R.call(v338,v561)
if (R.bin("==",v562,R.num("0")) or R.bin("<",v562,v559)) then
break
end
R.call(v329,v558)
local v563 = R.call(v363,v558,R.bin("+",v562,R.num("1")))
v560 = R.assign(v560,R.list("binary",v561,v560,v563))
end
do return v560 end

end
return R.None
end end
error("no matching clause for parse_binary") end)
v322["parse_binary"] = v363
v364 = R.fn("parse_unary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v564 = R.patternArg(A,K,0,"ps")

do
local v565 = R.call(v325,v564)
if ((R.bin("==",v565,"-") or R.bin("==",v565,"not")) or R.bin("==",v565,"!")) then
R.call(v329,v564)
do return R.list("unary",v565,R.call(v364,v564)) end
end
if R.bin("==",v565,"<-") then
R.call(v329,v564)
do return R.list("receive",R.call(v365,v564)) end
end
do return R.call(v365,v564) end

end
return R.None
end end
error("no matching clause for parse_unary") end)
v322["parse_unary"] = v364
v365 = R.fn("parse_postfix",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v566 = R.patternArg(A,K,0,"ps")

do
local v567 = R.call(v372,v566)
while true do
if R.bin("==",R.call(v325,v566),"(") then
R.call(v329,v566)
local v568 = R.call(v357,v566)
v567 = R.assign(v567,R.list("call",v567,v568))
elseif R.bin("==",R.call(v325,v566),".") then
R.call(v329,v566)
local v569 = R.call(v325,v566)
R.call(v329,v566)
v567 = R.assign(v567,R.list("field",v567,v569))
elseif R.bin("==",R.call(v325,v566),"[") then
R.call(v329,v566)
local v570 = R.call(v362,v566)
R.call(v331,v566,"]")
v567 = R.assign(v567,R.list("index",v567,v570))
elseif R.bin("==",R.call(v325,v566),"?") then
R.call(v329,v566)
v567 = R.assign(v567,R.list("propagate",v567))
else
break
end
end
do return v567 end

end
return R.None
end end
error("no matching clause for parse_postfix") end)
v322["parse_postfix"] = v365
v366 = R.fn("parse_map_entries",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","map_keys","vals"},false,false) then
local v571 = R.patternArg(A,K,0,"ps")
local v572 = R.patternArg(A,K,1,"map_keys")
local v573 = R.patternArg(A,K,2,"vals")

do
while (not R.call(v330,v571,"}")) do
local v574 = R.call(v324,v571)
local v575 = R.get(v574,R.num("0"))
local v576 = R.get(v574,R.num("1"))
if R.bin("==",v575,"atom") then
R.call(v329,v571)
local v577 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v576,R.num("2"),R.call(P["len"],v576))
R.call(P["push_back"],v572,R.list("atom",v577))
if R.call(v330,v571,":") then
R.call(P["push_back"],v573,R.call(v362,v571))
else
R.call(P["push_back"],v573,R.list("var",v577))
end
elseif R.bin("==",v575,"str") then
R.call(v329,v571)
R.call(P["push_back"],v572,R.list("str",v576))
R.call(v331,v571,":")
R.call(P["push_back"],v573,R.call(v362,v571))
elseif R.bin("==",v576,"[") then
R.call(v329,v571)
local v578 = R.call(v362,v571)
R.call(v331,v571,"]")
R.call(v331,v571,":")
R.call(P["push_back"],v572,v578)
R.call(P["push_back"],v573,R.call(v362,v571))
elseif R.bin("==",v575,"name") then
R.call(v329,v571)
R.call(P["push_back"],v572,R.list("atom",v576))
R.call(v331,v571,":")
R.call(P["push_back"],v573,R.call(v362,v571))
else
R.call(v323,R.bin("+","bad map key ",v576))
break
end
if (not R.call(v330,v571,",")) then
R.call(v331,v571,"}")
break
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_map_entries") end)
v322["parse_map_entries"] = v366
v367 = R.fn("parse_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v579 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v326,v579),"nl") then
do return R.list(R.call(v340,v579),true) end
end
local v580 = R.call(v362,v579)
do return R.list(R.list(R.list("expr",v580)),false) end

end
return R.None
end end
error("no matching clause for parse_branch_body") end)
v322["parse_branch_body"] = v367
v368 = R.fn("parse_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v581 = R.patternArg(A,K,0,"ps")

do
R.call(v329,v581)
local v582 = R.list()
local v583 = R.call(v362,v581)
R.call(v331,v581,":")
local v584 = R.call(v367,v581)
R.call(P["push_back"],v582,R.list(v583,R.get(v584,R.num("0"))))
local v585 = R.get(v584,R.num("1"))
while R.bin("==",R.call(v325,v581),"elif") do
R.call(v329,v581)
local v586 = R.call(v362,v581)
R.call(v331,v581,":")
local v587 = R.call(v367,v581)
R.call(P["push_back"],v582,R.list(v586,R.get(v587,R.num("0"))))
v585 = R.assign(v585,R.get(v587,R.num("1")))
end
local v588 = R.list()
if R.bin("==",R.call(v325,v581),"else") then
R.call(v329,v581)
R.call(v331,v581,":")
local v589 = R.call(v367,v581)
v588 = R.assign(v588,R.get(v589,R.num("0")))
v585 = R.assign(v585,R.get(v589,R.num("1")))
end
if v585 then
R.set(v581,R.num("2"),true)
end
do return R.list("ifexpr",v582,v588) end

end
return R.None
end end
error("no matching clause for parse_if_expr") end)
v322["parse_if_expr"] = v368
v369 = R.fn("parse_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v590 = R.patternArg(A,K,0,"ps")

do
R.call(v329,v590)
local v591 = R.list(R.call(v362,v590))
while R.call(v330,v590,",") do
R.call(P["push_back"],v591,R.call(v362,v590))
end
R.call(v331,v590,":")
R.call(v332,v590,"nl")
R.call(v332,v590,"indent")
local v592 = R.list()
while (R.bin("!=",R.call(v326,v590),"dedent") and R.bin("!=",R.call(v326,v590),"eof")) do
if R.bin("==",R.call(v326,v590),"nl") then
R.call(v329,v590)
else
local v593 = R.call(v343,v590)
local v594 = R.list()
if R.call(v330,v590,"when") then
v594 = R.assign(v594,R.list(R.call(v362,v590)))
end
R.call(v331,v590,"=>")
local v595 = R.list()
if R.bin("==",R.call(v326,v590),"nl") then
v595 = R.assign(v595,R.call(v340,v590))
elseif (R.bin("==",R.call(v325,v590),"_") and R.bin("==",R.call(v327,v590),"")) then
R.call(v329,v590)
R.call(v332,v590,"nl")
else
local v596 = R.call(v362,v590)
v595 = R.assign(v595,R.list(R.list("expr",v596)))
R.call(v333,v590)
end
R.call(P["push_back"],v592,R.list(v593,v594,v595))
end
end
R.call(v332,v590,"dedent")
R.set(v590,R.num("2"),true)
do return R.list("matchexpr",v591,v592) end

end
return R.None
end end
error("no matching clause for parse_match_expr") end)
v322["parse_match_expr"] = v369
v370 = R.fn("parse_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v597 = R.patternArg(A,K,0,"ps")
local v598 = R.patternArg(A,K,1,"kind")

do
R.call(v329,v597)
if R.bin("==",v598,"while") then
local v599 = R.call(v362,v597)
R.call(v331,v597,":")
local v600 = R.call(v340,v597)
R.set(v597,R.num("2"),true)
do return R.list("loopexpr","while",v599,R.list(),R.list(),v600) end
end
if (R.bin("==",v598,"for") or R.bin("==",v598,"efor")) then
local v601 = R.call(v343,v597)
R.call(v331,v597,"in")
local v602 = R.call(v362,v597)
R.call(v331,v597,":")
local v603 = R.call(v340,v597)
R.set(v597,R.num("2"),true)
do return R.list("loopexpr",v598,R.list("none"),v601,v602,v603) end
end
R.call(v331,v597,":")
local v604 = R.call(v340,v597)
R.set(v597,R.num("2"),true)
do return R.list("loopexpr","loop",R.list("none"),R.list(),R.list(),v604) end

end
return R.None
end end
error("no matching clause for parse_loop_expr") end)
v322["parse_loop_expr"] = v370
v371 = R.fn("parse_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v605 = R.patternArg(A,K,0,"ps")

do
local v606 = R.list()
if R.call(v330,v605,"}") then
do return v606 end
end
while true do
local v607 = R.call(v324,v605)
local v608 = R.get(v607,R.num("1"))
local v609 = R.list()
while ((R.bin("==",R.get(v607,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v608),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v608,R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v609,R.call(v358,v605))
if R.call(v330,v605,";") then
do local unused = R["None"] end
end
v607 = R.assign(v607,R.call(v324,v605))
v608 = R.assign(v608,R.get(v607,R.num("1")))
end
if R.bin(">",R.call(P["len"],v609),R.num("0")) then
if (R.bin("==",R.get(v607,R.num("0")),"name") and R.bin("==",R.call(v327,v605),":=")) then
R.call(v329,v605)
R.call(v329,v605)
R.call(P["push_back"],v606,R.list("decl",v608,R.list("decorate",v609,R.call(v362,v605))))
else
R.call(v323,"expected decorated declaration in closure")
end
elseif R.bin("==",R.get(v607,R.num("0")),"doc") then
R.call(v329,v605)
elseif R.bin("==",v608,"return") then
R.call(v329,v605)
if (R.bin("==",R.call(v325,v605),"}") or R.bin("==",R.call(v325,v605),";")) then
R.call(P["push_back"],v606,R.list("return",R.list("none")))
else
R.call(P["push_back"],v606,R.list("return",R.call(v362,v605)))
end
elseif R.bin("==",v608,"break") then
R.call(v329,v605)
if (R.bin("==",R.call(v325,v605),"}") or R.bin("==",R.call(v325,v605),";")) then
R.call(P["push_back"],v606,R.list("break"))
else
R.call(P["push_back"],v606,R.list("break_value",R.call(v362,v605)))
end
elseif (R.bin("==",R.get(v607,R.num("0")),"name") and R.bin("==",R.call(v327,v605),":=")) then
R.call(v329,v605)
R.call(v329,v605)
R.call(P["push_back"],v606,R.list("decl",v608,R.call(v362,v605)))
elseif R.call(v359,v605) then
local v610 = R.call(v362,v605)
R.call(v331,v605,"<-")
local v611 = R.call(v362,v605)
R.call(P["push_back"],v606,R.list("send",v610,v611))
else
local v612 = R.call(v362,v605)
if R.bin("==",R.call(v325,v605),"=") then
R.call(v329,v605)
R.call(P["push_back"],v606,R.list("assign",v612,R.call(v362,v605)))
else
R.call(P["push_back"],v606,R.list("expr",v612))
end
end
if R.call(v330,v605,"}") then
break
end
R.call(v331,v605,";")
if R.call(v330,v605,"}") then
break
end
end
do return v606 end

end
return R.None
end end
error("no matching clause for parse_closure_body") end)
v322["parse_closure_body"] = v371
v372 = R.fn("parse_primary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v613 = R.patternArg(A,K,0,"ps")

do
local v614 = R.call(v324,v613)
local v615 = R.get(v614,R.num("0"))
local v616 = R.get(v614,R.num("1"))
if R.bin("==",v616,"if") then
do return R.call(v368,v613) end
end
if R.bin("==",v616,"match") then
do return R.call(v369,v613) end
end
if (((R.bin("==",v616,"loop") or R.bin("==",v616,"while")) or R.bin("==",v616,"for")) or R.bin("==",v616,"efor")) then
do return R.call(v370,v613,v616) end
end
if R.bin("==",v616,"{") then
R.call(v329,v613)
local v617 = R.list()
local v618 = R.list()
R.call(v366,v613,v617,v618)
do return R.list("maplit","",v617,v618) end
end
if ((R.bin("==",v615,"name") and R.bin("==",R.call(v327,v613),"%")) and R.bin("==",R.get(R.call(v328,v613,R.num("2")),R.num("1")),"{")) then
R.call(v329,v613)
R.call(v329,v613)
R.call(v329,v613)
local v619 = R.list()
local v620 = R.list()
R.call(v366,v613,v619,v620)
do return R.list("maplit",v616,v619,v620) end
end
if R.bin("==",v616,"(") then
R.call(v329,v613)
if R.call(v330,v613,")") then
do return R.list("tuple",R.list()) end
end
local v621 = R.call(v362,v613)
if R.call(v330,v613,")") then
do return v621 end
end
R.call(v331,v613,",")
local v622 = R.list(v621)
while true do
if R.call(v330,v613,")") then
break
end
R.call(P["push_back"],v622,R.call(v362,v613))
if R.call(v330,v613,",") then
if R.call(v330,v613,")") then
break
end
else
R.call(v331,v613,")")
break
end
end
do return R.list("tuple",v622) end
end
if R.bin("==",v616,"[") then
R.call(v329,v613)
local v623 = R.list()
if (not R.call(v330,v613,"]")) then
while true do
R.call(P["push_back"],v623,R.call(v362,v613))
if R.call(v330,v613,",") then
if R.call(v330,v613,"]") then
break
end
else
R.call(v331,v613,"]")
break
end
end
end
do return R.list("list",v623) end
end
if (R.bin("==",v616,"|") or R.bin("==",v616,"||")) then
R.call(v329,v613)
local v624 = R.list()
local v625 = R.list()
local v626 = R.list()
if R.bin("==",v616,"|") then
local v627 = R.call(v349,v613)
v624 = R.assign(v624,R.get(v627,R.num("0")))
v625 = R.assign(v625,R.get(v627,R.num("1")))
v626 = R.assign(v626,R.get(v627,R.num("2")))
end
while R.bin("==",R.call(v326,v613),"nl") do
R.call(v329,v613)
end
R.call(v331,v613,"{")
local v628 = R.call(v371,v613)
do return R.list("closure",v624,v628,v625,v626) end
end
R.call(v329,v613)
if R.bin("==",v615,"num") then
do return R.list("num",v616) end
end
if R.bin("==",v615,"str") then
do return R.list("str",v616) end
end
if (R.bin("==",v616,"true") or R.bin("==",v616,"false")) then
do return R.list("bool",v616) end
end
if R.bin("==",v616,"None") then
do return R.list("none") end
end
if R.bin("==",v615,"atom") then
local v629 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v616,R.num("2"),R.call(P["len"],v616))
do return R.list("atom",v629) end
end
if R.bin("==",v615,"name") then
do return R.list("var",v616) end
end
R.call(v323,R.bin("+","unexpected token ",v616))
do return R.list("none") end

end
return R.None
end end
error("no matching clause for parse_primary") end)
v322["parse_primary"] = v372
end
local v630 = {__module=true}
do
local v631
local v632
local v633
local v634
local v635
local v636
local v637
local v638
local v639
v631 = R.fn("module_loaded",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v640 = R.patternArg(A,K,0,"root")
local v641 = R.patternArg(A,K,1,"ctx")

do
for v642 in R.iter(R.get(v641,R.num("3"))) do
if true then
local v643 = v642

if R.bin("==",R.get(v643,R.num("0")),v640) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loaded") end)
v630["module_loaded"] = v631
v632 = R.fn("module_loading",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v644 = R.patternArg(A,K,0,"root")
local v645 = R.patternArg(A,K,1,"ctx")

do
for v646 in R.iter(R.get(v645,R.num("13"))) do
if true then
local v647 = v646

if R.bin("==",v647,v644) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loading") end)
v630["module_loading"] = v632
v633 = R.fn("read_module_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir"},false,false) then
local v648 = R.patternArg(A,K,0,"root")
local v649 = R.patternArg(A,K,1,"dir")

do
local v650 = R.call(P["read_file"],R.bin("+",R.bin("+",R.bin("+",v649,"/"),v648),".simp"))
if (not R.call(P["is_err"],v650)) then
do return R.call(P["unwrap"],v650) end
end
local v651 = R.call(P["read_file"],R.bin("+",R.bin("+",R.bin("+",v649,"/"),v648),"/mod.simp"))
if R.call(P["is_err"],v651) then
R.call(v322["fail"],R.bin("+",R.bin("+",R.bin("+","missing module ",v648),": "),R.call(R["str"],R.call(P["unwrap_err"],v651))))
end
do return R.call(P["unwrap"],v651) end

end
return R.None
end end
error("no matching clause for read_module_source") end)
v630["read_module_source"] = v633
v634 = R.fn("collect_inline_mods",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v652 = R.patternArg(A,K,0,"stmts")
local v653 = R.patternArg(A,K,1,"out")

do
for v654 in R.iter(v652) do
if true then
local v655 = v654

if R.bin("==",R.get(v655,R.num("0")),"mod") then
R.call(P["push_back"],v653,R.get(v655,R.num("1")))
R.call(v634,R.get(v655,R.num("2")),v653)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_inline_mods") end)
v630["collect_inline_mods"] = v634
v635 = R.fn("name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v656 = R.patternArg(A,K,0,"items")
local v657 = R.patternArg(A,K,1,"want")

do
for v658 in R.iter(v656) do
if true then
local v659 = v658

if R.bin("==",v659,v657) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for name_in_list") end)
v630["name_in_list"] = v635
v636 = R.fn("load_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir","ctx"},false,false) then
local v660 = R.patternArg(A,K,0,"root")
local v661 = R.patternArg(A,K,1,"dir")
local v662 = R.patternArg(A,K,2,"ctx")

do
if R.call(v631,v660,v662) then
do return R["None"] end
end
if R.call(v632,v660,v662) then
R.call(v322["fail"],R.bin("+","import cycle at module ",v660))
end
R.call(P["push_back"],R.get(v662,R.num("13")),v660)
local v663 = R.call(v633,v660,v661)
local v664 = R.call(v271["lex"],v663)
local v665 = R.list(v664,R.num("0"),false,R.list())
local v666 = R.call(v322["parse_program"],v665)
R.call(v639,v666,v661,v662)
R.call(P["remove"],R.get(v662,R.num("13")),R.bin("-",R.call(P["len"],R.get(v662,R.num("13"))),R.num("1")))
R.call(P["push_back"],R.get(v662,R.num("3")),R.list(v660,v666))
do return R["None"] end

end
return R.None
end end
error("no matching clause for load_module") end)
v630["load_module"] = v636
v637 = R.fn("package_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v667 = R.patternArg(A,K,0,"root")
local v668 = R.patternArg(A,K,1,"ctx")

do
if R.bin("<=",R.call(P["len"],v668),R.num("14")) then
do return false end
end
do return R.call(v635,R.get(v668,R.num("14")),v667) end

end
return R.None
end end
error("no matching clause for package_root") end)
v630["package_root"] = v637
v638 = R.fn("resolve_uses_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx","inline_names"},false,false) then
local v669 = R.patternArg(A,K,0,"stmts")
local v670 = R.patternArg(A,K,1,"dir")
local v671 = R.patternArg(A,K,2,"ctx")
local v672 = R.patternArg(A,K,3,"inline_names")

do
for v673 in R.iter(v669) do
if true then
local v674 = v673

if R.bin("==",R.get(v674,R.num("0")),"use") then
local v675 = R.get(v674,R.num("1"))
if R.bin(">",R.call(P["len"],v675),R.num("0")) then
local v676 = R.get(R.get(v675,R.num("0")),R.num("1"))
if ((R.bin("!=",v676,"FunTools") and (not R.call(v635,v672,v676))) and (not R.call(v637,v676,v671))) then
R.call(v636,v676,v670,v671)
end
end
elseif R.bin("==",R.get(v674,R.num("0")),"mod") then
R.call(v638,R.get(v674,R.num("2")),v670,v671,v672)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses_with") end)
v630["resolve_uses_with"] = v638
v639 = R.fn("resolve_uses",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx"},false,false) then
local v677 = R.patternArg(A,K,0,"stmts")
local v678 = R.patternArg(A,K,1,"dir")
local v679 = R.patternArg(A,K,2,"ctx")

do
local v680 = R.list()
R.call(v634,v677,v680)
R.call(v638,v677,v678,v679,v680)
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses") end)
v630["resolve_uses"] = v639
end
local v681 = {__module=true}
do
local v682
local v683
local v684
local v685
local v686
local v687
local v688
local v689
local v690
local v691
local v692
local v693
local v694
local v695
local v696
local v697
local v698
local v699
local v700
v682 = R.fn("in_type_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v701 = R.patternArg(A,K,0,"items")
local v702 = R.patternArg(A,K,1,"want")

do
for v703 in R.iter(v701) do
if true then
local v704 = v703

if R.bin("==",v704,v702) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_type_list") end)
v681["in_type_list"] = v682
v683 = R.fn("type_starts_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v705 = R.patternArg(A,K,0,"s")

do
do return (R.bin(">",R.call(P["len"],v705),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v705,R.num("1"),R.num("1")),"'")) end

end
return R.None
end end
error("no matching clause for type_starts_quote") end)
v681["type_starts_quote"] = v683
v684 = R.fn("type_text_slice",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","start","stop"},false,false) then
local v706 = R.patternArg(A,K,0,"items")
local v707 = R.patternArg(A,K,1,"start")
local v708 = R.patternArg(A,K,2,"stop")

do
local v709 = R.list()
local v710 = v707
while (R.bin("<",v710,v708) and R.bin("<",v710,R.call(P["len"],v706))) do
R.call(P["push_back"],v709,R.get(v706,v710))
v710 = R.assign(v710,R.bin("+",v710,R.num("1")))
end
do return v709 end

end
return R.None
end end
error("no matching clause for type_text_slice") end)
v681["type_text_slice"] = v684
v685 = R.fn("normalize_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens"},false,false) then
local v711 = R.patternArg(A,K,0,"tokens")

do
local v712 = R.list()
local v713 = R.num("0")
while R.bin("<",v713,R.call(P["len"],v711)) do
local v714 = R.get(v711,v713)
if ((R.bin("==",v714,"'") and R.bin("<",R.bin("+",v713,R.num("1")),R.call(P["len"],v711))) and R.bin("!=",R.get(v711,R.bin("+",v713,R.num("1"))),"(")) then
R.call(P["push_back"],v712,R.bin("+","'",R.get(v711,R.bin("+",v713,R.num("1")))))
v713 = R.assign(v713,R.bin("+",v713,R.num("2")))
else
R.call(P["push_back"],v712,v714)
v713 = R.assign(v713,R.bin("+",v713,R.num("1")))
end
end
do return v712 end

end
return R.None
end end
error("no matching clause for normalize_type_tokens") end)
v681["normalize_type_tokens"] = v685
v686 = R.fn("find_type_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"aliases","name"},false,false) then
local v715 = R.patternArg(A,K,0,"aliases")
local v716 = R.patternArg(A,K,1,"name")

do
for v717 in R.iter(v715) do
if true then
local v718 = v717

if R.bin("==",R.get(v718,R.num("0")),v716) then
do return v718 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for find_type_alias") end)
v681["find_type_alias"] = v686
v687 = R.fn("alias_param_index",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","tok"},false,false) then
local v719 = R.patternArg(A,K,0,"params")
local v720 = R.patternArg(A,K,1,"tok")

do
local v721 = R.num("0")
while R.bin("<",v721,R.call(P["len"],v719)) do
if R.bin("==",R.get(v719,v721),v720) then
do return v721 end
end
v721 = R.assign(v721,R.bin("+",v721,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for alias_param_index") end)
v681["alias_param_index"] = v687
v688 = R.fn("type_quote_arg",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v722 = R.patternArg(A,K,0,"body")

do
if R.bin("==",R.call(P["len"],v722),R.num("0")) then
do return R.list() end
end
local v723 = false
local v724 = R.num("0")
for v725 in R.iter(v722) do
if true then
local v726 = v725

if (R.bin("==",v726,"(") or R.bin("==",v726,"[")) then
v724 = R.assign(v724,R.bin("+",v724,R.num("1")))
elseif (R.bin("==",v726,")") or R.bin("==",v726,"]")) then
v724 = R.assign(v724,R.bin("-",v724,R.num("1")))
elseif (R.bin("==",v726,"|") and R.bin("==",v724,R.num("0"))) then
v723 = R.assign(v723,true)
end
end end
if (v723 or R.bin("==",R.get(v722,R.num("0")),"(")) then
local v727 = R.list("'","(")
for v728 in R.iter(v722) do
if true then
local v729 = v728

R.call(P["push_back"],v727,v729)
end end
R.call(P["push_back"],v727,")")
do return v727 end
end
if R.call(v683,R.get(v722,R.num("0"))) then
do return v722 end
end
local v730 = R.list(R.bin("+","'",R.get(v722,R.num("0"))))
local v731 = R.num("1")
while R.bin("<",v731,R.call(P["len"],v722)) do
R.call(P["push_back"],v730,R.get(v722,v731))
v731 = R.assign(v731,R.bin("+",v731,R.num("1")))
end
do return v730 end

end
return R.None
end end
error("no matching clause for type_quote_arg") end)
v681["type_quote_arg"] = v688
v689 = R.fn("type_group_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","open_at"},false,false) then
local v732 = R.patternArg(A,K,0,"tokens")
local v733 = R.patternArg(A,K,1,"open_at")

do
local v734 = R.num("0")
local v735 = v733
while R.bin("<",v735,R.call(P["len"],v732)) do
if R.bin("==",R.get(v732,v735),"(") then
v734 = R.assign(v734,R.bin("+",v734,R.num("1")))
elseif R.bin("==",R.get(v732,v735),")") then
v734 = R.assign(v734,R.bin("-",v734,R.num("1")))
if R.bin("==",v734,R.num("0")) then
do return v735 end
end
end
v735 = R.assign(v735,R.bin("+",v735,R.num("1")))
end
do return R.bin("-",R.call(P["len"],v732),R.num("1")) end

end
return R.None
end end
error("no matching clause for type_group_end") end)
v681["type_group_end"] = v689
v690 = R.fn("expand_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars","depth"},false,false) then
local v736 = R.patternArg(A,K,0,"tokens")
local v737 = R.patternArg(A,K,1,"aliases")
local v738 = R.patternArg(A,K,2,"vars")
local v739 = R.patternArg(A,K,3,"depth")

do
if (R.bin(">",v739,R.num("32")) or R.bin("==",R.call(P["len"],v737),R.num("0"))) then
do return v736 end
end
local v740 = R.list()
local v741 = R.num("0")
while R.bin("<",v741,R.call(P["len"],v736)) do
local v742 = R.get(v736,v741)
if ((R.bin("==",v742,"'") and R.bin("<",R.bin("+",v741,R.num("1")),R.call(P["len"],v736))) and R.bin("==",R.get(v736,R.bin("+",v741,R.num("1"))),"(")) then
local v743 = R.call(v689,v736,R.bin("+",v741,R.num("1")))
local v744 = R.call(v684,v736,R.bin("+",v741,R.num("2")),v743)
R.call(P["push_back"],v740,"'")
R.call(P["push_back"],v740,"(")
for v745 in R.iter(R.call(v690,v744,v737,v738,R.bin("+",v739,R.num("1")))) do
if true then
local v746 = v745

R.call(P["push_back"],v740,v746)
end end
R.call(P["push_back"],v740,")")
v741 = R.assign(v741,R.bin("+",v743,R.num("1")))
elseif (R.call(v683,v742) and R.bin(">",R.call(P["len"],v742),R.num("1"))) then
local v747 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v742,R.num("2"),R.call(P["len"],v742))
local v748 = R.list()
if (not R.call(v682,v738,v747)) then
v748 = R.assign(v748,R.call(v686,v737,v747))
end
if (R.bin(">",R.call(P["len"],v748),R.num("0")) and R.bin("==",R.call(P["len"],R.get(v748,R.num("1"))),R.num("0"))) then
local v749 = R.call(v690,R.get(v748,R.num("2")),v737,v738,R.bin("+",v739,R.num("1")))
for v750 in R.iter(R.call(v688,v749)) do
if true then
local v751 = v750

R.call(P["push_back"],v740,v751)
end end
v741 = R.assign(v741,R.bin("+",v741,R.num("1")))
else
R.call(P["push_back"],v740,v742)
v741 = R.assign(v741,R.bin("+",v741,R.num("1")))
end
else
local v752 = R.call(v686,v737,v742)
if R.bin("==",R.call(P["len"],v752),R.num("0")) then
R.call(P["push_back"],v740,v742)
v741 = R.assign(v741,R.bin("+",v741,R.num("1")))
elseif R.bin("==",R.call(P["len"],R.get(v752,R.num("1"))),R.num("0")) then
for v753 in R.iter(R.call(v690,R.get(v752,R.num("2")),v737,v738,R.bin("+",v739,R.num("1")))) do
if true then
local v754 = v753

R.call(P["push_back"],v740,v754)
end end
v741 = R.assign(v741,R.bin("+",v741,R.num("1")))
else
local v755 = R.call(P["len"],R.get(v752,R.num("1")))
local v756 = R.list()
local v757 = R.bin("+",v741,R.num("1"))
while (R.bin("<",R.call(P["len"],v756),v755) and R.bin("<",v757,R.call(P["len"],v736))) do
if ((R.bin("==",R.get(v736,v757),"'") and R.bin("<",R.bin("+",v757,R.num("1")),R.call(P["len"],v736))) and R.bin("==",R.get(v736,R.bin("+",v757,R.num("1"))),"(")) then
local v758 = R.call(v689,v736,R.bin("+",v757,R.num("1")))
R.call(P["push_back"],v756,R.call(v684,v736,v757,R.bin("+",v758,R.num("1"))))
v757 = R.assign(v757,R.bin("+",v758,R.num("1")))
else
R.call(P["push_back"],v756,R.list(R.get(v736,v757)))
v757 = R.assign(v757,R.bin("+",v757,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v756),v755) then
local v759 = R.list()
for v760 in R.iter(R.get(v752,R.num("2"))) do
if true then
local v761 = v760

local v762 = R.call(v687,R.get(v752,R.num("1")),v761)
if R.bin(">=",v762,R.num("0")) then
for v763 in R.iter(R.call(v690,R.get(v756,v762),v737,v738,R.bin("+",v739,R.num("1")))) do
if true then
local v764 = v763

R.call(P["push_back"],v759,v764)
end end
else
R.call(P["push_back"],v759,v761)
end
end end
for v765 in R.iter(R.call(v690,v759,v737,v738,R.bin("+",v739,R.num("1")))) do
if true then
local v766 = v765

R.call(P["push_back"],v740,v766)
end end
v741 = R.assign(v741,v757)
else
R.call(P["push_back"],v740,v742)
v741 = R.assign(v741,R.bin("+",v741,R.num("1")))
end
end
end
end
do return v740 end

end
return R.None
end end
error("no matching clause for expand_type_tokens") end)
v681["expand_type_tokens"] = v690
v691 = R.fn("ts_peek",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v767 = R.patternArg(A,K,0,"ts")

do
local v768 = R.get(v767,R.num("0"))
local v769 = R.get(v767,R.num("1"))
if R.bin("<",v769,R.call(P["len"],v768)) then
do return R.get(v768,v769) end
end
do return "" end

end
return R.None
end end
error("no matching clause for ts_peek") end)
v681["ts_peek"] = v691
v692 = R.fn("ts_next",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v770 = R.patternArg(A,K,0,"ts")

do
local v771 = R.call(v691,v770)
R.set(v770,R.num("1"),R.bin("+",R.get(v770,R.num("1")),R.num("1")))
do return v771 end

end
return R.None
end end
error("no matching clause for ts_next") end)
v681["ts_next"] = v692
v693 = R.fn("parse_type_union",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v772 = R.patternArg(A,K,0,"ts")

do
local v773 = R.list(R.call(v694,v772,R.call(v692,v772)))
while R.bin("==",R.call(v691,v772),"|") do
R.call(v692,v772)
R.call(P["push_back"],v773,R.call(v694,v772,R.call(v692,v772)))
end
if R.bin("==",R.call(P["len"],v773),R.num("1")) then
do return R.get(v773,R.num("0")) end
end
do return R.list("type","|",v773,R.list()) end

end
return R.None
end end
error("no matching clause for parse_type_union") end)
v681["parse_type_union"] = v693
v694 = R.fn("parse_type_from",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts","first"},false,false) then
local v774 = R.patternArg(A,K,0,"ts")
local v775 = R.patternArg(A,K,1,"first")

do
local v776 = R.list()
local v777 = R.list()
local v778 = (((R.bin("==",v775,"List") or R.bin("==",v775,"Option")) or R.bin("==",v775,"Iterable")) or R.bin("==",v775,"Iterator"))
while R.call(v683,R.call(v691,v774)) do
local v779 = R.call(v692,v774)
local v780 = R.list()
if (R.bin("==",v779,"'") and R.bin("==",R.call(v691,v774),"(")) then
R.call(v692,v774)
v780 = R.assign(v780,R.call(v693,v774))
if R.bin("==",R.call(v691,v774),")") then
R.call(v692,v774)
end
elseif v778 then
v780 = R.assign(v780,R.call(v694,v774,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v779,R.num("2"),R.call(P["len"],v779))))
else
v780 = R.assign(v780,R.list("type",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v779,R.num("2"),R.call(P["len"],v779)),R.list(),R.list()))
end
R.call(P["push_back"],v776,v780)
if v778 then
break
end
end
if R.bin("==",R.call(v691,v774),"%") then
R.call(v692,v774)
if R.bin("==",R.call(v691,v774),"{") then
R.call(v692,v774)
end
while (R.bin("!=",R.call(v691,v774),"}") and R.bin("!=",R.call(v691,v774),"")) do
R.call(P["push_back"],v777,R.call(v692,v774))
if R.bin("==",R.call(v691,v774),",") then
R.call(v692,v774)
end
end
if R.bin("==",R.call(v691,v774),"}") then
R.call(v692,v774)
end
end
if R.bin("==",R.call(v691,v774),"?") then
R.call(v692,v774)
v775 = R.assign(v775,R.bin("+",v775,"?"))
end
do return R.list("type",v775,v776,v777) end

end
return R.None
end end
error("no matching clause for parse_type_from") end)
v681["parse_type_from"] = v694
v695 = R.fn("hex_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v781 = R.patternArg(A,K,0,"n")

do
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v781,R.num("1")),R.bin("+",v781,R.num("1"))) end

end
return R.None
end end
error("no matching clause for hex_digit") end)
v681["hex_digit"] = v695
v696 = R.fn("encode_map_key",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"k"},false,false) then
local v782 = R.patternArg(A,K,0,"k")

do
if R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v782,R.num("1"),R.num("1")),"\"") then
do return v782 end
end
local v783 = "s"
local v784 = R.num("2")
local v785 = R.bin("-",R.call(P["len"],v782),R.num("1"))
while R.bin("<=",v784,v785) do
local v786 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v782,v784)
if (R.bin("==",v786,R.num("92")) and R.bin("<=",R.bin("+",v784,R.num("1")),v785)) then
v784 = R.assign(v784,R.bin("+",v784,R.num("1")))
v786 = R.assign(v786,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v782,v784))
if R.bin("==",v786,R.num("110")) then
v786 = R.assign(v786,R.num("10"))
elseif R.bin("==",v786,R.num("116")) then
v786 = R.assign(v786,R.num("9"))
elseif R.bin("==",v786,R.num("114")) then
v786 = R.assign(v786,R.num("13"))
end
end
local v787 = R.num("0")
local v788 = v786
while R.bin(">=",v788,R.num("16")) do
v788 = R.assign(v788,R.bin("-",v788,R.num("16")))
v787 = R.assign(v787,R.bin("+",v787,R.num("1")))
end
v783 = R.assign(v783,R.bin("+",R.bin("+",v783,R.call(v695,v787)),R.call(v695,v788)))
v784 = R.assign(v784,R.bin("+",v784,R.num("1")))
end
do return v783 end

end
return R.None
end end
error("no matching clause for encode_map_key") end)
v681["encode_map_key"] = v696
v697 = R.fn("encode_type_node",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","vars","is_arg"},false,false) then
local v789 = R.patternArg(A,K,0,"node")
local v790 = R.patternArg(A,K,1,"vars")
local v791 = R.patternArg(A,K,2,"is_arg")

do
local v792 = R.get(v789,R.num("1"))
if (v791 and R.call(v682,v790,R.bin("+","'",v792))) then
do return R.bin("+","'",v792) end
end
local v793 = R.get(v789,R.num("2"))
local v794 = R.get(v789,R.num("3"))
if R.bin(">",R.call(P["len"],v794),R.num("0")) then
local v795 = R.list()
for v796 in R.iter(v794) do
if true then
local v797 = v796

R.call(P["push_back"],v795,R.call(v696,v797))
end end
do return R.bin("+",R.bin("+",R.bin("+",v792,"%{"),R.call(P["join"],v795,",")),"}") end
end
if R.bin("==",R.call(P["len"],v793),R.num("0")) then
do return v792 end
end
local v798 = R.list()
for v799 in R.iter(v793) do
if true then
local v800 = v799

R.call(P["push_back"],v798,R.call(v697,v800,v790,true))
end end
if R.bin("==",v792,"|") then
do return R.call(P["join"],v798,"|") end
end
do return R.bin("+",R.bin("+",R.bin("+",v792,"["),R.call(P["join"],v798,",")),"]") end

end
return R.None
end end
error("no matching clause for encode_type_node") end)
v681["encode_type_node"] = v697
v698 = R.fn("type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v801 = R.patternArg(A,K,0,"tokens")
local v802 = R.patternArg(A,K,1,"aliases")
local v803 = R.patternArg(A,K,2,"vars")

do
local v804 = R.call(v685,v801)
do return R.call(v690,v804,v802,v803,R.num("0")) end

end
return R.None
end end
error("no matching clause for type_tokens") end)
v681["type_tokens"] = v698
v699 = R.fn("type_encode",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v805 = R.patternArg(A,K,0,"tokens")
local v806 = R.patternArg(A,K,1,"aliases")
local v807 = R.patternArg(A,K,2,"vars")

do
local v808 = R.call(v698,v805,v806,v807)
if R.bin("==",R.call(P["len"],v808),R.num("0")) then
do return "" end
end
local v809 = R.list(v808,R.num("0"))
local v810 = R.call(v693,v809)
do return R.call(v697,v810,v807,false) end

end
return R.None
end end
error("no matching clause for type_encode") end)
v681["type_encode"] = v699
v700 = R.fn("type_display",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v811 = R.patternArg(A,K,0,"tokens")
local v812 = R.patternArg(A,K,1,"aliases")
local v813 = R.patternArg(A,K,2,"vars")

do
local v814 = R.call(v698,v811,v812,v813)
do return R.call(P["join"],v814,"") end

end
return R.None
end end
error("no matching clause for type_display") end)
v681["type_display"] = v700
end
local v815 = {__module=true}
do
local v816
local v817
local v818
local v819
local v820
local v821
local v822
local v823
local v824
local v825
local v826
local v827
local v828
local v829
local v830
local v831
local v832
local v833
local v834
local v835
local v836
local v837
local v838
local v839
local v840
local v841
local v842
local v843
local v844
local v845
local v846
local v847
local v848
local v849
local v850
local v851
local v852
local v853
local v854
local v855
local v856
local v857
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
v816 = R.fn("builtin_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list("Lua","print","str","Some","Ok","Err","chan","channel","spawn","join","send","recv","receive","close","select","yield","C","cdef","loadlib","cstr","filter","map","transform","size","len","empty","all","any","for_each","sum","reduce","fold","collect","enumerate","range","zip","keys","values","at","front","back","capacity","reserve","shrink_to_fit","insert","push_back","push_front","push","append","emplace_back","remove","pop_back","pop_front","pop","erase","clear","resize","extend","assign","slice","swap","reverse","sort","sorted","find_if","find","contains","count","split","join","lower","upper","trim","trim_start","trim_end","starts_with","ends_with","replace","utf8_len","utf8_chars","utf8_slice","is_some","is_none","is_ok","is_err","ok","err","unwrap","unwrap_err","expect","expect_err","unwrap_or","unwrap_or_else","map_err","and_then","or_else","or","ok_or","ok_or_else","is_some_and","is_ok_and","inspect","map_or","map_or_else","flatten","flat_map","filter_map","partition","group_by","unique","take","skip","take_while","skip_while","min_by","max_by","sort_by","index_of","sum_by","entries","has_key","get_or","merge","map_values","put","update","abs","min","max","clamp","floor","ceil","round","gcd","divmod","parse_int","parse_decimal","sqrt","pow","random","random_int","random_seed","cli_args","env","read_file","write_file","read_stdin","exit","path_join","path_dirname","path_basename","path_ext") end

end
return R.None
end end
error("no matching clause for builtin_list") end)
v815["builtin_list"] = v816
v817 = R.fn("in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v873 = R.patternArg(A,K,0,"items")
local v874 = R.patternArg(A,K,1,"want")

do
for v875 in R.iter(v873) do
if true then
local v876 = v875

if R.bin("==",v876,v874) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_list") end)
v815["in_list"] = v817
v818 = R.fn("is_builtin",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v877 = R.patternArg(A,K,0,"name")

do
do return R.call(v817,R.call(v816),v877) end

end
return R.None
end end
error("no matching clause for is_builtin") end)
v815["is_builtin"] = v818
v819 = R.fn("builtin_ref",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v878 = R.patternArg(A,K,0,"name")

do
if ((((((((((((((((((R.bin("==",v878,"Lua") or R.bin("==",v878,"print")) or R.bin("==",v878,"str")) or R.bin("==",v878,"Some")) or R.bin("==",v878,"Ok")) or R.bin("==",v878,"Err")) or R.bin("==",v878,"chan")) or R.bin("==",v878,"channel")) or R.bin("==",v878,"spawn")) or R.bin("==",v878,"send")) or R.bin("==",v878,"recv")) or R.bin("==",v878,"receive")) or R.bin("==",v878,"close")) or R.bin("==",v878,"select")) or R.bin("==",v878,"yield")) or R.bin("==",v878,"C")) or R.bin("==",v878,"cdef")) or R.bin("==",v878,"loadlib")) or R.bin("==",v878,"cstr")) then
do return R.bin("+",R.bin("+","R[",R.call(v839,v878)),"]") end
end
do return R.bin("+",R.bin("+","P[",R.call(v839,v878)),"]") end

end
return R.None
end end
error("no matching clause for builtin_ref") end)
v815["builtin_ref"] = v819
v820 = R.fn("is_user_fn",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v879 = R.patternArg(A,K,0,"name")
local v880 = R.patternArg(A,K,1,"ctx")

do
do return R.call(v817,R.get(v880,R.num("0")),v879) end

end
return R.None
end end
error("no matching clause for is_user_fn") end)
v815["is_user_fn"] = v820
v821 = R.fn("add_local_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"out","name"},false,false) then
local v881 = R.patternArg(A,K,0,"out")
local v882 = R.patternArg(A,K,1,"name")

do
if (not R.call(v817,v881,v882)) then
R.call(P["push_back"],v881,v882)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_local_name") end)
v815["add_local_name"] = v821
v822 = R.fn("collect_pat_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","out"},false,false) then
local v883 = R.patternArg(A,K,0,"pat")
local v884 = R.patternArg(A,K,1,"out")

do
local v885 = R.get(v883,R.num("0"))
if R.bin("==",v885,"pann") then
R.call(v822,R.get(v883,R.num("1")),v884)
elseif R.bin("==",v885,"pvar") then
R.call(v821,v884,R.get(v883,R.num("1")))
elseif R.bin("==",v885,"plist") then
for v886 in R.iter(R.get(v883,R.num("1"))) do
if true then
local v887 = v886

R.call(v822,v887,v884)
end end
for v888 in R.iter(R.get(v883,R.num("2"))) do
if true then
local v889 = v888

R.call(v822,v889,v884)
end end
elseif R.bin("==",v885,"ptag") then
for v890 in R.iter(R.get(v883,R.num("2"))) do
if true then
local v891 = v890

R.call(v822,v891,v884)
end end
elseif R.bin("==",v885,"ptuple") then
for v892 in R.iter(R.get(v883,R.num("1"))) do
if true then
local v893 = v892

R.call(v822,v893,v884)
end end
elseif R.bin("==",v885,"pmap") then
for v894 in R.iter(R.get(v883,R.num("2"))) do
if true then
local v895 = v894

R.call(v823,v895,v884)
end end
for v896 in R.iter(R.get(v883,R.num("3"))) do
if true then
local v897 = v896

R.call(v822,v897,v884)
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_pat_locals") end)
v815["collect_pat_locals"] = v822
v823 = R.fn("collect_expr_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","out"},false,false) then
local v898 = R.patternArg(A,K,0,"node")
local v899 = R.patternArg(A,K,1,"out")

do
local v900 = R.get(v898,R.num("0"))
if R.bin("==",v900,"closure") then
for v901 in R.iter(R.get(v898,R.num("1"))) do
if true then
local v902 = v901

R.call(v822,v902,v899)
end end
if (R.bin(">",R.call(P["len"],v898),R.num("3")) and R.bin(">",R.call(P["len"],R.get(v898,R.num("3"))),R.num("0"))) then
R.call(v822,R.get(v898,R.num("3")),v899)
end
if (R.bin(">",R.call(P["len"],v898),R.num("4")) and R.bin(">",R.call(P["len"],R.get(v898,R.num("4"))),R.num("0"))) then
R.call(v822,R.get(v898,R.num("4")),v899)
end
R.call(v824,R.get(v898,R.num("2")),v899)
elseif R.bin("==",v900,"decorate") then
for v903 in R.iter(R.get(v898,R.num("1"))) do
if true then
local v904 = v903

R.call(v823,v904,v899)
end end
R.call(v823,R.get(v898,R.num("2")),v899)
elseif R.bin("==",v900,"ifexpr") then
for v905 in R.iter(R.get(v898,R.num("1"))) do
if true then
local v906 = v905

R.call(v823,R.get(v906,R.num("0")),v899)
R.call(v824,R.get(v906,R.num("1")),v899)
end end
R.call(v824,R.get(v898,R.num("2")),v899)
elseif R.bin("==",v900,"matchexpr") then
for v907 in R.iter(R.get(v898,R.num("1"))) do
if true then
local v908 = v907

R.call(v823,v908,v899)
end end
for v909 in R.iter(R.get(v898,R.num("2"))) do
if true then
local v910 = v909

R.call(v822,R.get(v910,R.num("0")),v899)
for v911 in R.iter(R.get(v910,R.num("1"))) do
if true then
local v912 = v911

R.call(v823,v912,v899)
end end
R.call(v824,R.get(v910,R.num("2")),v899)
end end
elseif R.bin("==",v900,"loopexpr") then
R.call(v823,R.get(v898,R.num("2")),v899)
if R.bin(">",R.call(P["len"],R.get(v898,R.num("3"))),R.num("0")) then
R.call(v822,R.get(v898,R.num("3")),v899)
end
if R.bin(">",R.call(P["len"],R.get(v898,R.num("4"))),R.num("0")) then
R.call(v823,R.get(v898,R.num("4")),v899)
end
R.call(v824,R.get(v898,R.num("5")),v899)
elseif R.bin("==",v900,"call") then
R.call(v823,R.get(v898,R.num("1")),v899)
for v913 in R.iter(R.get(v898,R.num("2"))) do
if true then
local v914 = v913

R.call(v823,v914,v899)
end end
elseif R.bin("==",v900,"field") then
R.call(v823,R.get(v898,R.num("1")),v899)
elseif R.bin("==",v900,"index") then
R.call(v823,R.get(v898,R.num("1")),v899)
R.call(v823,R.get(v898,R.num("2")),v899)
elseif (R.bin("==",v900,"list") or R.bin("==",v900,"tuple")) then
for v915 in R.iter(R.get(v898,R.num("1"))) do
if true then
local v916 = v915

R.call(v823,v916,v899)
end end
elseif R.bin("==",v900,"maplit") then
for v917 in R.iter(R.get(v898,R.num("2"))) do
if true then
local v918 = v917

R.call(v823,v918,v899)
end end
for v919 in R.iter(R.get(v898,R.num("3"))) do
if true then
local v920 = v919

R.call(v823,v920,v899)
end end
elseif R.bin("==",v900,"unary") then
R.call(v823,R.get(v898,R.num("2")),v899)
elseif R.bin("==",v900,"binary") then
R.call(v823,R.get(v898,R.num("2")),v899)
R.call(v823,R.get(v898,R.num("3")),v899)
elseif R.bin("==",v900,"propagate") then
R.call(v823,R.get(v898,R.num("1")),v899)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_expr_locals") end)
v815["collect_expr_locals"] = v823
v824 = R.fn("collect_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v921 = R.patternArg(A,K,0,"stmts")
local v922 = R.patternArg(A,K,1,"out")

do
for v923 in R.iter(v921) do
if true then
local v924 = v923

local v925 = R.get(v924,R.num("0"))
if R.bin("==",v925,"decl") then
R.call(v821,v922,R.get(v924,R.num("1")))
R.call(v823,R.get(v924,R.num("2")),v922)
elseif R.bin("==",v925,"decl_typed") then
R.call(v821,v922,R.get(v924,R.num("1")))
R.call(v823,R.get(v924,R.num("3")),v922)
elseif R.bin("==",v925,"destructure") then
R.call(v822,R.get(v924,R.num("1")),v922)
R.call(v823,R.get(v924,R.num("2")),v922)
elseif R.bin("==",v925,"labeled") then
R.call(v824,R.get(v924,R.num("2")),v922)
elseif R.bin("==",v925,"assign") then
if R.bin("==",R.get(R.get(v924,R.num("1")),R.num("0")),"var") then
R.call(v821,v922,R.get(R.get(v924,R.num("1")),R.num("1")))
end
R.call(v823,R.get(v924,R.num("2")),v922)
elseif R.bin("==",v925,"expr") then
R.call(v823,R.get(v924,R.num("1")),v922)
elseif R.bin("==",v925,"return") then
R.call(v823,R.get(v924,R.num("1")),v922)
elseif R.bin("==",v925,"break_value") then
R.call(v823,R.get(v924,R.num("1")),v922)
elseif R.bin("==",v925,"send") then
R.call(v823,R.get(v924,R.num("1")),v922)
R.call(v823,R.get(v924,R.num("2")),v922)
elseif R.bin("==",v925,"go") then
R.call(v823,R.get(v924,R.num("1")),v922)
elseif R.bin("==",v925,"yield") then
R.call(v823,R.get(v924,R.num("1")),v922)
elseif R.bin("==",v925,"select") then
for v926 in R.iter(R.get(v924,R.num("1"))) do
if true then
local v927 = v926

if R.bin("==",R.get(v927,R.num("0")),"recv") then
if R.bin("!=",R.get(v927,R.num("1")),"") then
R.call(v821,v922,R.get(v927,R.num("1")))
end
R.call(v823,R.get(v927,R.num("2")),v922)
R.call(v824,R.get(v927,R.num("3")),v922)
elseif R.bin("==",R.get(v927,R.num("0")),"send") then
R.call(v823,R.get(v927,R.num("1")),v922)
R.call(v823,R.get(v927,R.num("2")),v922)
R.call(v824,R.get(v927,R.num("3")),v922)
else
R.call(v824,R.get(v927,R.num("1")),v922)
end
end end
elseif R.bin("==",v925,"if") then
for v928 in R.iter(R.get(v924,R.num("1"))) do
if true then
local v929 = v928

R.call(v823,R.get(v929,R.num("0")),v922)
R.call(v824,R.get(v929,R.num("1")),v922)
end end
R.call(v824,R.get(v924,R.num("2")),v922)
elseif R.bin("==",v925,"while") then
R.call(v823,R.get(v924,R.num("1")),v922)
R.call(v824,R.get(v924,R.num("2")),v922)
elseif R.bin("==",v925,"for") then
R.call(v822,R.get(v924,R.num("1")),v922)
R.call(v823,R.get(v924,R.num("2")),v922)
R.call(v824,R.get(v924,R.num("3")),v922)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_stmt_locals") end)
v815["collect_stmt_locals"] = v824
v825 = R.fn("copy_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v930 = R.patternArg(A,K,0,"items")

do
local v931 = R.list()
for v932 in R.iter(v930) do
if true then
local v933 = v932

R.call(P["push_back"],v931,v933)
end end
do return v931 end

end
return R.None
end end
error("no matching clause for copy_list") end)
v815["copy_list"] = v825
v826 = R.fn("ctx_extra",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","idx"},false,false) then
local v934 = R.patternArg(A,K,0,"ctx")
local v935 = R.patternArg(A,K,1,"idx")

do
if R.bin(">",R.call(P["len"],v934),v935) then
do return R.get(v934,v935) end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ctx_extra") end)
v815["ctx_extra"] = v826
v827 = R.fn("var_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v936 = R.patternArg(A,K,0,"name")

do
if (R.bin(">",R.call(P["len"],v936),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v936,R.num("1"),R.num("1")),"$")) then
do return R.bin("+","priv_",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v936,R.num("2"),R.call(P["len"],v936))) end
end
do return v936 end

end
return R.None
end end
error("no matching clause for var_name") end)
v815["var_name"] = v827
v828 = R.fn("is_private_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v937 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">",R.call(P["len"],v937),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v937,R.num("1"),R.num("1")),"$")) end

end
return R.None
end end
error("no matching clause for is_private_name") end)
v815["is_private_name"] = v828
v829 = R.fn("lookup_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v938 = R.patternArg(A,K,0,"ctx")
local v939 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v938),R.num("10")) then
do return "" end
end
local v940 = R.get(v938,R.num("10"))
local v941 = R.bin("-",R.call(P["len"],v940),R.num("1"))
while R.bin(">=",v941,R.num("0")) do
if R.bin("==",R.get(R.get(v940,v941),R.num("0")),v939) then
do return R.get(R.get(v940,v941),R.num("1")) end
end
v941 = R.assign(v941,R.bin("-",v941,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for lookup_binding") end)
v815["lookup_binding"] = v829
v830 = R.fn("add_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v942 = R.patternArg(A,K,0,"ctx")
local v943 = R.patternArg(A,K,1,"name")
local v944 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v942,R.num("10")),R.list(v943,v944))
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_binding") end)
v815["add_binding"] = v830
v831 = R.fn("prealloc_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v945 = R.patternArg(A,K,0,"ctx")
local v946 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v945),R.num("12")) then
do return "" end
end
for v947 in R.iter(R.get(v945,R.num("12"))) do
if true then
local v948 = v947

if R.bin("==",R.get(v948,R.num("0")),v946) then
do return R.get(v948,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for prealloc_get") end)
v815["prealloc_get"] = v831
v832 = R.fn("prealloc_add",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v949 = R.patternArg(A,K,0,"ctx")
local v950 = R.patternArg(A,K,1,"name")
local v951 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v949,R.num("12")),R.list(v950,v951))
do return R["None"] end

end
return R.None
end end
error("no matching clause for prealloc_add") end)
v815["prealloc_add"] = v832
v833 = R.fn("fresh_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v952 = R.patternArg(A,K,0,"ctx")
local v953 = R.patternArg(A,K,1,"prefix")

do
local v954 = R.get(v952,R.num("11"))
local v955 = R.get(v954,R.num("0"))
R.set(v954,R.num("0"),R.bin("+",v955,R.num("1")))
do return R.bin("+",R.bin("+","_",v953),R.call(R["str"],v955)) end

end
return R.None
end end
error("no matching clause for fresh_name") end)
v815["fresh_name"] = v833
v834 = R.fn("child_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","extra"},false,false) then
local v956 = R.patternArg(A,K,0,"ctx")
local v957 = R.patternArg(A,K,1,"extra")

do
local v958 = R.call(v825,R.call(v826,v956,R.num("5")))
for v959 in R.iter(v957) do
if true then
local v960 = v959

R.call(v821,v958,v960)
end end
local v961 = R.call(v825,R.call(v826,v956,R.num("6")))
do return R.list(R.get(v956,R.num("0")),R.get(v956,R.num("1")),R.get(v956,R.num("2")),R.get(v956,R.num("3")),R.get(v956,R.num("4")),v958,v961,R.call(v825,R.call(v826,v956,R.num("7"))),R.call(v825,R.call(v826,v956,R.num("8"))),R.call(v825,R.call(v826,v956,R.num("9"))),R.call(v825,R.call(v826,v956,R.num("10"))),R.call(v826,v956,R.num("11")),R.call(v825,R.call(v826,v956,R.num("12")))) end

end
return R.None
end end
error("no matching clause for child_ctx") end)
v815["child_ctx"] = v834
v835 = R.fn("child_label_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v962 = R.patternArg(A,K,0,"ctx")
local v963 = R.patternArg(A,K,1,"label")

do
local v964 = R.call(v825,R.call(v826,v962,R.num("6")))
R.call(P["push_back"],v964,v963)
local v965 = R.call(v825,R.call(v826,v962,R.num("5")))
do return R.list(R.get(v962,R.num("0")),R.get(v962,R.num("1")),R.get(v962,R.num("2")),R.get(v962,R.num("3")),R.get(v962,R.num("4")),v965,v964,R.call(v825,R.call(v826,v962,R.num("7"))),R.call(v825,R.call(v826,v962,R.num("8"))),R.call(v825,R.call(v826,v962,R.num("9"))),R.call(v825,R.call(v826,v962,R.num("10"))),R.call(v826,v962,R.num("11")),R.call(v825,R.call(v826,v962,R.num("12")))) end

end
return R.None
end end
error("no matching clause for child_label_ctx") end)
v815["child_label_ctx"] = v835
v836 = R.fn("label_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v966 = R.patternArg(A,K,0,"ctx")
local v967 = R.patternArg(A,K,1,"label")

do
if R.bin("<=",R.call(P["len"],v966),R.num("6")) then
do return false end
end
for v968 in R.iter(R.get(v966,R.num("6"))) do
if true then
local v969 = v968

if R.bin("==",v969,v967) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_present") end)
v815["label_present"] = v836
v837 = R.fn("alias_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v970 = R.patternArg(A,K,0,"name")
local v971 = R.patternArg(A,K,1,"ctx")

do
for v972 in R.iter(R.get(v971,R.num("4"))) do
if true then
local v973 = v972

if R.bin("==",R.get(v973,R.num("0")),v970) then
do return R.get(v973,R.num("1")) end
end
end end
for v974 in R.iter(R.get(v971,R.num("1"))) do
if true then
local v975 = v974

if R.bin("==",R.get(v975,R.num("0")),v970) then
do return R.get(v975,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for alias_target") end)
v815["alias_target"] = v837
v838 = R.fn("module_field_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","field","ctx"},false,false) then
local v976 = R.patternArg(A,K,0,"root")
local v977 = R.patternArg(A,K,1,"field")
local v978 = R.patternArg(A,K,2,"ctx")

do
for v979 in R.iter(R.get(v978,R.num("2"))) do
if true then
local v980 = v979

if R.bin("==",R.get(v980,R.num("0")),v976) then
if R.call(v817,R.get(v980,R.num("1")),v977) then
do return R.bin("+",R.bin("+",R.bin("+","simp_",v976),"__"),v977) end
end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for module_field_target") end)
v815["module_field_target"] = v838
v839 = R.fn("lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v981 = R.patternArg(A,K,0,"s")

do
local v982 = R.list()
R.call(P["push_back"],v982,"\"")
local v983 = R.num("1")
local v984 = R.call(P["len"],v981)
while R.bin("<=",v983,v984) do
local v985 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v981,v983)
if R.bin("==",v985,R.num("34")) then
R.call(P["push_back"],v982,"\\\"")
elseif R.bin("==",v985,R.num("92")) then
R.call(P["push_back"],v982,"\\\\")
elseif R.bin("==",v985,R.num("10")) then
R.call(P["push_back"],v982,"\\n")
elseif R.bin("==",v985,R.num("13")) then
R.call(P["push_back"],v982,"\\r")
elseif R.bin("==",v985,R.num("9")) then
R.call(P["push_back"],v982,"\\t")
else
R.call(P["push_back"],v982,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v981,v983,v983))
end
v983 = R.assign(v983,R.bin("+",v983,R.num("1")))
end
R.call(P["push_back"],v982,"\"")
do return R.call(P["join"],v982,"") end

end
return R.None
end end
error("no matching clause for lua_quote") end)
v815["lua_quote"] = v839
v840 = R.fn("trim_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v986 = R.patternArg(A,K,0,"s")

do
local v987 = R.num("1")
local v988 = R.call(P["len"],v986)
while (R.bin("<=",v987,v988) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v986,v987),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v986,v987),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v986,v987),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v986,v987),R.num("13")))) do
v987 = R.assign(v987,R.bin("+",v987,R.num("1")))
end
while (R.bin(">=",v988,v987) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v986,v988),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v986,v988),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v986,v988),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v986,v988),R.num("13")))) do
v988 = R.assign(v988,R.bin("-",v988,R.num("1")))
end
if R.bin("<",v988,v987) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v986,v987,v988) end

end
return R.None
end end
error("no matching clause for trim_text") end)
v815["trim_text"] = v840
v841 = R.fn("interpolation_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","open_at","last"},false,false) then
local v989 = R.patternArg(A,K,0,"raw")
local v990 = R.patternArg(A,K,1,"open_at")
local v991 = R.patternArg(A,K,2,"last")

do
local v992 = R.num("1")
local v993 = R.bin("+",v990,R.num("1"))
local v994 = R.num("0")
while R.bin("<=",v993,v991) do
local v995 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v989,v993)
if R.bin("!=",v994,R.num("0")) then
if R.bin("==",v995,R.num("92")) then
v993 = R.assign(v993,R.bin("+",v993,R.num("2")))
elseif R.bin("==",v995,v994) then
v994 = R.assign(v994,R.num("0"))
v993 = R.assign(v993,R.bin("+",v993,R.num("1")))
else
v993 = R.assign(v993,R.bin("+",v993,R.num("1")))
end
elseif (R.bin("==",v995,R.num("34")) or R.bin("==",v995,R.num("96"))) then
v994 = R.assign(v994,v995)
v993 = R.assign(v993,R.bin("+",v993,R.num("1")))
elseif R.bin("==",v995,R.num("123")) then
v992 = R.assign(v992,R.bin("+",v992,R.num("1")))
v993 = R.assign(v993,R.bin("+",v993,R.num("1")))
elseif R.bin("==",v995,R.num("125")) then
v992 = R.assign(v992,R.bin("-",v992,R.num("1")))
if R.bin("==",v992,R.num("0")) then
do return v993 end
end
v993 = R.assign(v993,R.bin("+",v993,R.num("1")))
else
v993 = R.assign(v993,R.bin("+",v993,R.num("1")))
end
end
R.call(v322["fail"],"unterminated string interpolation")
do return v991 end

end
return R.None
end end
error("no matching clause for interpolation_end") end)
v815["interpolation_end"] = v841
v842 = R.fn("normalize_triple_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v996 = R.patternArg(A,K,0,"body")

do
local v997 = false
local v998 = R.num("1")
local v999 = R.call(P["len"],v996)
while R.bin("<=",v998,v999) do
local v1000 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v996,v998)
if (R.bin("==",v1000,R.num("10")) or R.bin("==",v1000,R.num("13"))) then
v997 = R.assign(v997,true)
end
v998 = R.assign(v998,R.bin("+",v998,R.num("1")))
end
local v1001 = R.list()
local v1002 = R.num("1")
local v1003 = R.num("1")
while true do
local v1004 = v1002
while (R.bin("<=",v1004,v999) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v996,v1004),R.num("10"))) do
v1004 = R.assign(v1004,R.bin("+",v1004,R.num("1")))
end
local v1005 = R.bin("-",v1004,R.num("1"))
if (R.bin(">=",v1005,v1002) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v996,v1005),R.num("13"))) then
v1005 = R.assign(v1005,R.bin("-",v1005,R.num("1")))
end
local v1006 = v1002
if v997 then
local v1007 = v1002
while (R.bin("<=",v1007,v1005) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v996,v1007),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v996,v1007),R.num("9")))) do
v1007 = R.assign(v1007,R.bin("+",v1007,R.num("1")))
end
if (R.bin("<=",v1007,v1005) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v996,v1007),R.num("124"))) then
v1006 = R.assign(v1006,R.bin("+",v1007,R.num("1")))
end
end
R.call(P["push_back"],v1001,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v996,v1006,v1005))
if R.bin(">",v1004,v999) then
break
end
R.call(P["push_back"],v1001,"\n")
v1002 = R.assign(v1002,R.bin("+",v1004,R.num("1")))
end
do return R.call(P["join"],v1001,"") end

end
return R.None
end end
error("no matching clause for normalize_triple_content") end)
v815["normalize_triple_content"] = v842
v843 = R.fn("cg_string_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"content","ctx"},false,false) then
local v1008 = R.patternArg(A,K,0,"content")
local v1009 = R.patternArg(A,K,1,"ctx")

do
local v1010 = R.call(P["len"],v1008)
local v1011 = R.list()
local v1012 = R.list()
local v1013 = R.num("1")
while R.bin("<=",v1013,v1010) do
local v1014 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1008,v1013)
if R.bin("==",v1014,R.num("92")) then
if R.bin(">",R.bin("+",v1013,R.num("1")),v1010) then
R.call(v322["fail"],"unterminated string escape")
end
local v1015 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1008,R.bin("+",v1013,R.num("1")))
if R.bin("==",v1015,R.num("110")) then
R.call(P["push_back"],v1012,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("10")))
elseif R.bin("==",v1015,R.num("116")) then
R.call(P["push_back"],v1012,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("9")))
elseif R.bin("==",v1015,R.num("114")) then
R.call(P["push_back"],v1012,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("13")))
elseif ((((((R.bin("==",v1015,R.num("92")) or R.bin("==",v1015,R.num("34"))) or R.bin("==",v1015,R.num("39"))) or R.bin("==",v1015,R.num("123"))) or R.bin("==",v1015,R.num("125"))) or R.bin("==",v1015,R.num("36"))) or R.bin("==",v1015,R.num("35"))) then
R.call(P["push_back"],v1012,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v1015))
else
R.call(v322["fail"],R.bin("+","invalid string escape near ",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1008,v1013,R.bin("+",v1013,R.num("1")))))
end
v1013 = R.assign(v1013,R.bin("+",v1013,R.num("2")))
elseif (R.bin("==",v1014,R.num("123")) or (((R.bin("==",v1014,R.num("36")) or R.bin("==",v1014,R.num("35"))) and R.bin("<=",R.bin("+",v1013,R.num("1")),v1010)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1008,R.bin("+",v1013,R.num("1"))),R.num("123")))) then
local v1016 = v1013
if (R.bin("==",v1014,R.num("36")) or R.bin("==",v1014,R.num("35"))) then
v1016 = R.assign(v1016,R.bin("+",v1013,R.num("1")))
end
if R.bin(">",R.call(P["len"],v1012),R.num("0")) then
R.call(P["push_back"],v1011,R.call(v839,R.call(P["join"],v1012,"")))
v1012 = R.assign(v1012,R.list())
end
local v1017 = R.call(v841,v1008,v1016,v1010)
local v1018 = R.call(v840,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1008,R.bin("+",v1016,R.num("1")),R.bin("-",v1017,R.num("1"))))
if R.bin("==",v1018,"") then
R.call(v322["fail"],"empty string interpolation")
end
local v1019 = R.call(v271["lex"],v1018)
local v1020 = R.list(v1019,R.num("0"),false,R.list())
local v1021 = R.call(v322["parse_expr"],v1020)
R.call(P["push_back"],v1011,R.bin("+",R.bin("+","R.str(",R.call(v849,v1021,v1009)),")"))
v1013 = R.assign(v1013,R.bin("+",v1017,R.num("1")))
else
R.call(P["push_back"],v1012,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1008,v1013,v1013))
v1013 = R.assign(v1013,R.bin("+",v1013,R.num("1")))
end
end
if R.bin(">",R.call(P["len"],v1012),R.num("0")) then
R.call(P["push_back"],v1011,R.call(v839,R.call(P["join"],v1012,"")))
end
if R.bin("==",R.call(P["len"],v1011),R.num("0")) then
do return "\"\"" end
end
if R.bin("==",R.call(P["len"],v1011),R.num("1")) then
do return R.get(v1011,R.num("0")) end
end
do return R.bin("+",R.bin("+","(",R.call(P["join"],v1011," .. ")),")") end

end
return R.None
end end
error("no matching clause for cg_string_content") end)
v815["cg_string_content"] = v843
v844 = R.fn("cg_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","ctx"},false,false) then
local v1022 = R.patternArg(A,K,0,"raw")
local v1023 = R.patternArg(A,K,1,"ctx")

do
if (R.bin(">=",R.call(P["len"],v1022),R.num("6")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1022,R.num("1"),R.num("3")),"\"\"\"")) then
local v1024 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1022,R.num("4"),R.bin("-",R.call(P["len"],v1022),R.num("3")))
do return R.call(v843,R.call(v842,v1024),v1023) end
end
do return R.call(v843,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1022,R.num("2"),R.bin("-",R.call(P["len"],v1022),R.num("1"))),v1023) end

end
return R.None
end end
error("no matching clause for cg_string") end)
v815["cg_string"] = v844
v845 = R.fn("spaces",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"level"},false,false) then
local v1025 = R.patternArg(A,K,0,"level")

do
local v1026 = R.list()
local v1027 = R.num("0")
while R.bin("<",v1027,v1025) do
R.call(P["push_back"],v1026,"    ")
v1027 = R.assign(v1027,R.bin("+",v1027,R.num("1")))
end
do return R.call(P["join"],v1026,"") end

end
return R.None
end end
error("no matching clause for spaces") end)
v815["spaces"] = v845
v846 = R.fn("cg_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","body","level","ctx"},false,false) then
local v1028 = R.patternArg(A,K,0,"lines")
local v1029 = R.patternArg(A,K,1,"body")
local v1030 = R.patternArg(A,K,2,"level")
local v1031 = R.patternArg(A,K,3,"ctx")

do
local v1032 = R.num("0")
while R.bin("<",v1032,R.call(P["len"],v1029)) do
local v1033 = R.get(v1029,v1032)
if (R.bin("==",v1032,R.bin("-",R.call(P["len"],v1029),R.num("1"))) and R.bin("==",R.get(v1033,R.num("0")),"expr")) then
R.call(P["push_back"],v1028,R.bin("+",R.bin("+",R.bin("+",R.call(v845,v1030),"do return "),R.call(v849,R.get(v1033,R.num("1")),v1031))," end"))
else
R.call(v854,v1028,v1033,v1030,v1031)
end
v1032 = R.assign(v1032,R.bin("+",v1032,R.num("1")))
end
R.call(P["push_back"],v1028,R.bin("+",R.call(v845,v1030),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_closure_body") end)
v815["cg_closure_body"] = v846
v847 = R.fn("cg_closure",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1034 = R.patternArg(A,K,0,"node")
local v1035 = R.patternArg(A,K,1,"ctx")

do
local v1036 = R.get(v1034,R.num("1"))
local v1037 = R.get(v1034,R.num("2"))
local v1038 = R.list()
local v1039 = R.list()
if R.bin(">",R.call(P["len"],v1034),R.num("3")) then
v1038 = R.assign(v1038,R.get(v1034,R.num("3")))
end
if R.bin(">",R.call(P["len"],v1034),R.num("4")) then
v1039 = R.assign(v1039,R.get(v1034,R.num("4")))
end
local v1040 = R.list()
for v1041 in R.iter(v1036) do
if true then
local v1042 = v1041

R.call(v822,v1042,v1040)
end end
if R.bin(">",R.call(P["len"],v1038),R.num("0")) then
R.call(v822,v1038,v1040)
end
if R.bin(">",R.call(P["len"],v1039),R.num("0")) then
R.call(v822,v1039,v1040)
end
R.call(v824,v1037,v1040)
local v1043 = R.call(v834,v1035,v1040)
R.set(v1043,R.num("7"),R.list())
R.set(v1043,R.num("8"),R.list())
local v1044 = R.list()
for v1045 in R.iter(v1036) do
if true then
local v1046 = v1045

R.call(P["push_back"],v1044,R.call(v861,v1046))
end end
local v1047 = R.bin("+",R.bin("+","{",R.call(P["join"],v1044,", ")),"}")
local v1048 = R.list()
local v1049 = R.list()
local v1050 = R.list()
local v1051 = R.num("0")
while R.bin("<",v1051,R.call(P["len"],v1036)) do
local v1052 = R.call(v861,R.get(v1036,v1051))
local v1053 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1051)),", "),v1052),")")
local v1054 = R.call(v862,R.get(v1036,v1051),v1053,v1050,v1043)
if R.bin("!=",R.get(v1054,R.num("0")),"true") then
R.call(P["push_back"],v1048,R.get(v1054,R.num("0")))
end
for v1055 in R.iter(R.get(v1054,R.num("1"))) do
if true then
local v1056 = v1055

R.call(P["push_back"],v1049,v1056)
end end
v1051 = R.assign(v1051,R.bin("+",v1051,R.num("1")))
end
local v1057 = "false"
if R.bin(">",R.call(P["len"],v1038),R.num("0")) then
v1057 = R.assign(v1057,"true")
end
local v1058 = "false"
if R.bin(">",R.call(P["len"],v1039),R.num("0")) then
v1058 = R.assign(v1058,"true")
end
if R.bin(">",R.call(P["len"],v1038),R.num("0")) then
local v1059 = R.call(v862,v1038,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1036))),")"),v1050,v1043)
if R.bin("!=",R.get(v1059,R.num("0")),"true") then
R.call(P["push_back"],v1048,R.get(v1059,R.num("0")))
end
for v1060 in R.iter(R.get(v1059,R.num("1"))) do
if true then
local v1061 = v1060

R.call(P["push_back"],v1049,v1061)
end end
end
if R.bin(">",R.call(P["len"],v1039),R.num("0")) then
local v1062 = R.call(v862,v1039,R.bin("+",R.bin("+","R.patternKeys(K,",v1047),")"),v1050,v1043)
if R.bin("!=",R.get(v1062,R.num("0")),"true") then
R.call(P["push_back"],v1048,R.get(v1062,R.num("0")))
end
for v1063 in R.iter(R.get(v1062,R.num("1"))) do
if true then
local v1064 = v1063

R.call(P["push_back"],v1049,v1064)
end end
end
local v1065 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1047),","),v1057),","),v1058),")")
if R.bin(">",R.call(P["len"],v1048),R.num("0")) then
v1065 = R.assign(v1065,R.bin("+",R.bin("+",v1065," and "),R.call(P["join"],v1048," and ")))
end
local v1066 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v839,"<closure>")),",function(...) local A,K=R.args(...)"))
R.call(P["push_back"],v1066,"    local G={}")
R.call(P["push_back"],v1066,R.bin("+",R.bin("+","    if ",v1065)," then"))
for v1067 in R.iter(v1049) do
if true then
local v1068 = v1067

R.call(P["push_back"],v1066,R.bin("+","        ",v1068))
end end
R.call(v846,v1066,v1037,R.num("3"),v1043)
R.call(P["push_back"],v1066,"    end")
R.call(P["push_back"],v1066,R.bin("+",R.bin("+","    error(",R.call(v839,"no matching clause for <closure>")),")"))
R.call(P["push_back"],v1066,"end)")
do return R.call(P["join"],v1066,"\n") end

end
return R.None
end end
error("no matching clause for cg_closure") end)
v815["cg_closure"] = v847
v848 = R.fn("cg_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args","ctx"},false,false) then
local v1069 = R.patternArg(A,K,0,"args")
local v1070 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1069),R.num("0")) then
do return "" end
end
local v1071 = R.list()
for v1072 in R.iter(v1069) do
if true then
local v1073 = v1072

local v1074 = R.get(v1073,R.num("0"))
if R.bin("==",v1074,"spread") then
R.call(P["push_back"],v1071,R.bin("+",R.bin("+","R.spread(",R.call(v849,R.get(v1073,R.num("1")),v1070)),")"))
elseif R.bin("==",v1074,"kwspread") then
R.call(P["push_back"],v1071,R.bin("+",R.bin("+","R.kw(",R.call(v849,R.get(v1073,R.num("1")),v1070)),")"))
elseif R.bin("==",v1074,"named") then
R.call(P["push_back"],v1071,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.named(",R.call(v839,R.get(v1073,R.num("1")))),", "),R.call(v849,R.get(v1073,R.num("2")),v1070)),")"))
else
R.call(P["push_back"],v1071,R.call(v849,v1073,v1070))
end
end end
do return R.bin("+",", ",R.call(P["join"],v1071,", ")) end

end
return R.None
end end
error("no matching clause for cg_args") end)
v815["cg_args"] = v848
v849 = R.fn("cg_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1075 = R.patternArg(A,K,0,"node")
local v1076 = R.patternArg(A,K,1,"ctx")

do
local v1077 = R.get(v1075,R.num("0"))
if R.bin("==",v1077,"num") then
do return R.bin("+",R.bin("+","R.num(",R.call(v839,R.get(v1075,R.num("1")))),")") end
end
if R.bin("==",v1077,"str") then
local v1078 = R.get(v1075,R.num("1"))
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1078,R.num("1"),R.num("1")),"`") then
local v1079 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1078,R.num("2"),R.bin("-",R.call(P["len"],v1078),R.num("1")))
do return R.call(v839,v1079) end
end
do return R.call(v844,v1078,v1076) end
end
if R.bin("==",v1077,"bool") then
do return R.get(v1075,R.num("1")) end
end
if R.bin("==",v1077,"none") then
do return "R.None" end
end
if R.bin("==",v1077,"atom") then
do return R.bin("+",R.bin("+","R.atom(",R.call(v839,R.get(v1075,R.num("1")))),")") end
end
if R.bin("==",v1077,"var") then
local v1080 = R.get(v1075,R.num("1"))
if (R.bin(">",R.call(P["len"],v1076),R.num("5")) and R.call(v817,R.get(v1076,R.num("5")),v1080)) then
do return R.bin("+","v_",R.call(v827,v1080)) end
end
local v1081 = R.call(v829,v1076,v1080)
if R.bin("!=",v1081,"") then
do return v1081 end
end
local v1082 = R.call(v837,v1080,v1076)
if R.bin("!=",v1082,"") then
do return v1082 end
end
if R.call(v820,v1080,v1076) then
do return R.bin("+","simp_",v1080) end
end
if R.call(v818,v1080) then
do return R.call(v819,v1080) end
end
do return R.bin("+","v_",R.call(v827,v1080)) end
end
if R.bin("==",v1077,"list") then
local v1083 = R.get(v1075,R.num("1"))
local v1084 = R.list()
for v1085 in R.iter(v1083) do
if true then
local v1086 = v1085

R.call(P["push_back"],v1084,R.call(v849,v1086,v1076))
end end
do return R.bin("+",R.bin("+","R.list(",R.call(P["join"],v1084,", ")),")") end
end
if R.bin("==",v1077,"tuple") then
local v1087 = R.get(v1075,R.num("1"))
local v1088 = R.list()
for v1089 in R.iter(v1087) do
if true then
local v1090 = v1089

R.call(P["push_back"],v1088,R.call(v849,v1090,v1076))
end end
do return R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1088,", ")),")") end
end
if R.bin("==",v1077,"propagate") then
do return R.bin("+",R.bin("+","R.propagate(",R.call(v849,R.get(v1075,R.num("1")),v1076)),")") end
end
if R.bin("==",v1077,"receive") then
do return R.bin("+",R.bin("+","(function(v) if v==nil then return R.None end return v end)(R.recv(",R.call(v849,R.get(v1075,R.num("1")),v1076)),"))") end
end
if R.bin("==",v1077,"decorate") then
local v1091 = R.call(v849,R.get(v1075,R.num("2")),v1076)
local v1092 = R.get(v1075,R.num("1"))
local v1093 = R.bin("-",R.call(P["len"],v1092),R.num("1"))
while R.bin(">=",v1093,R.num("0")) do
v1091 = R.assign(v1091,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v849,R.get(v1092,v1093),v1076)),", "),v1091),")"))
v1093 = R.assign(v1093,R.bin("-",v1093,R.num("1")))
end
do return v1091 end
end
if R.bin("==",v1077,"field") then
local v1094 = R.get(v1075,R.num("1"))
if (R.bin("==",R.get(v1094,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1076),R.num("5")) and R.call(v817,R.get(v1076,R.num("5")),R.get(v1094,R.num("1")))))) then
local v1095 = R.call(v838,R.get(v1094,R.num("1")),R.get(v1075,R.num("2")),v1076)
if R.bin("!=",v1095,"") then
do return v1095 end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",R.call(v849,R.get(v1075,R.num("1")),v1076)),", "),R.call(v839,R.get(v1075,R.num("2")))),")") end
end
if R.bin("==",v1077,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v849,R.get(v1075,R.num("1")),v1076)),", "),R.call(v849,R.get(v1075,R.num("2")),v1076)),")") end
end
if R.bin("==",v1077,"call") then
local v1096 = R.get(v1075,R.num("1"))
if R.bin("==",R.get(v1096,R.num("0")),"field") then
local v1097 = R.get(v1096,R.num("1"))
local v1098 = R.get(v1096,R.num("2"))
if (R.bin("==",R.get(v1097,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1076),R.num("5")) and R.call(v817,R.get(v1076,R.num("5")),R.get(v1097,R.num("1")))))) then
local v1099 = R.call(v838,R.get(v1097,R.num("1")),v1098,v1076)
if R.bin("!=",v1099,"") then
do return R.bin("+",R.bin("+",R.bin("+","R.call(",v1099),R.call(v848,R.get(v1075,R.num("2")),v1076)),")") end
end
end
local v1100 = R.bin("+","v_",R.call(v827,v1098))
if (R.bin(">",R.call(P["len"],v1076),R.num("5")) and R.call(v817,R.get(v1076,R.num("5")),v1098)) then
v1100 = R.assign(v1100,R.bin("+","v_",R.call(v827,v1098)))
else
local v1101 = R.call(v829,v1076,v1098)
if R.bin("!=",v1101,"") then
v1100 = R.assign(v1100,v1101)
else
local v1102 = R.call(v837,v1098,v1076)
if R.bin("!=",v1102,"") then
v1100 = R.assign(v1100,v1102)
elseif R.call(v820,v1098,v1076) then
v1100 = R.assign(v1100,R.bin("+","simp_",v1098))
elseif R.call(v818,v1098) then
v1100 = R.assign(v1100,R.call(v819,v1098))
end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.dot(",R.call(v849,v1097,v1076)),", "),R.call(v839,v1098)),", "),v1100),R.call(v848,R.get(v1075,R.num("2")),v1076)),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v849,v1096,v1076)),R.call(v848,R.get(v1075,R.num("2")),v1076)),")") end
end
if R.bin("==",v1077,"closure") then
do return R.call(v847,v1075,v1076) end
end
if R.bin("==",v1077,"maplit") then
local v1103 = R.get(v1075,R.num("1"))
local v1104 = R.get(v1075,R.num("2"))
local v1105 = R.get(v1075,R.num("3"))
local v1106 = R.list()
local v1107 = R.num("0")
while R.bin("<",v1107,R.call(P["len"],v1104)) do
R.call(P["push_back"],v1106,R.call(v849,R.get(v1104,v1107),v1076))
R.call(P["push_back"],v1106,R.call(v849,R.get(v1105,v1107),v1076))
v1107 = R.assign(v1107,R.bin("+",v1107,R.num("1")))
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.map(",R.call(v839,v1103)),",{"),R.call(P["join"],v1106,",")),"})") end
end
if R.bin("==",v1077,"ifexpr") then
do return R.call(v856,v1075,v1076) end
end
if R.bin("==",v1077,"matchexpr") then
do return R.call(v857,v1075,v1076) end
end
if R.bin("==",v1077,"loopexpr") then
do return R.call(v858,v1075,v1076) end
end
if R.bin("==",v1077,"unary") then
local v1108 = R.get(v1075,R.num("1"))
local v1109 = R.call(v849,R.get(v1075,R.num("2")),v1076)
if (R.bin("==",v1108,"not") or R.bin("==",v1108,"!")) then
do return R.bin("+",R.bin("+","(not ",v1109),")") end
end
if R.bin("==",v1108,"-") then
do return R.bin("+",R.bin("+","R.neg(",v1109),")") end
end
do return v1109 end
end
if R.bin("==",v1077,"binary") then
local v1110 = R.get(v1075,R.num("1"))
local v1111 = R.call(v849,R.get(v1075,R.num("2")),v1076)
local v1112 = R.call(v849,R.get(v1075,R.num("3")),v1076)
if (R.bin("==",v1110,"and") or R.bin("==",v1110,"&&")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1111)," and "),v1112),")") end
end
if (R.bin("==",v1110,"or") or R.bin("==",v1110,"||")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1111)," or "),v1112),")") end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.bin(",R.call(v839,v1110)),", "),v1111),", "),v1112),")") end
end
do return "R.None" end

end
return R.None
end end
error("no matching clause for cg_expr") end)
v815["cg_expr"] = v849
v850 = R.fn("cg_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1113 = R.patternArg(A,K,0,"lines")
local v1114 = R.patternArg(A,K,1,"stmts")
local v1115 = R.patternArg(A,K,2,"level")
local v1116 = R.patternArg(A,K,3,"ctx")

do
for v1117 in R.iter(v1114) do
if true then
local v1118 = v1117

R.call(v854,v1113,v1118,v1115,v1116)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_body") end)
v815["cg_body"] = v850
v851 = R.fn("cg_go_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1119 = R.patternArg(A,K,0,"lines")
local v1120 = R.patternArg(A,K,1,"node")
local v1121 = R.patternArg(A,K,2,"level")
local v1122 = R.patternArg(A,K,3,"ctx")

do
local v1123 = R.call(v845,v1121)
if R.bin("==",R.get(v1120,R.num("0")),"call") then
local v1124 = R.get(v1120,R.num("1"))
local v1125 = R.get(v1120,R.num("2"))
if R.bin("==",R.get(v1124,R.num("0")),"field") then
local v1126 = R.get(v1124,R.num("1"))
local v1127 = R.get(v1124,R.num("2"))
local v1128 = R.bin("+","v_",R.call(v827,v1127))
if (R.bin(">",R.call(P["len"],v1122),R.num("5")) and R.call(v817,R.get(v1122,R.num("5")),v1127)) then
v1128 = R.assign(v1128,R.bin("+","v_",R.call(v827,v1127)))
else
local v1129 = R.call(v829,v1122,v1127)
if R.bin("!=",v1129,"") then
v1128 = R.assign(v1128,v1129)
else
local v1130 = R.call(v837,v1127,v1122)
if R.bin("!=",v1130,"") then
v1128 = R.assign(v1128,v1130)
elseif R.call(v820,v1127,v1122) then
v1128 = R.assign(v1128,R.bin("+","simp_",v1127))
elseif R.call(v818,v1127) then
v1128 = R.assign(v1128,R.call(v819,v1127))
end
end
end
R.call(P["push_back"],v1119,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1123,"R.spawn(R.dot, "),R.call(v849,v1126,v1122)),", "),R.call(v839,v1127)),", "),v1128),R.call(v848,v1125,v1122)),")"))
else
R.call(P["push_back"],v1119,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1123,"R.spawn(R.call, "),R.call(v849,v1124,v1122)),R.call(v848,v1125,v1122)),")"))
end
else
R.call(P["push_back"],v1119,R.bin("+",R.bin("+",R.bin("+",v1123,"R.spawn(R.call, "),R.call(v849,v1120,v1122)),")"))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_go_stmt") end)
v815["cg_go_stmt"] = v851
v852 = R.fn("cg_select",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1131 = R.patternArg(A,K,0,"lines")
local v1132 = R.patternArg(A,K,1,"node")
local v1133 = R.patternArg(A,K,2,"level")
local v1134 = R.patternArg(A,K,3,"ctx")

do
local v1135 = R.call(v845,v1133)
local v1136 = R.call(v845,R.bin("+",v1133,R.num("1")))
local v1137 = R.get(v1132,R.num("1"))
R.call(P["push_back"],v1131,R.bin("+",v1135,"do"))
R.call(P["push_back"],v1131,R.bin("+",v1136,"local _cases = {}"))
local v1138 = R.num("1")
local v1139 = false
local v1140 = R.list()
for v1141 in R.iter(v1137) do
if true then
local v1142 = v1141

if R.bin("==",R.get(v1142,R.num("0")),"default") then
v1139 = R.assign(v1139,true)
v1140 = R.assign(v1140,R.get(v1142,R.num("1")))
else
if R.bin("==",R.get(v1142,R.num("0")),"recv") then
R.call(P["push_back"],v1131,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1136,"_cases["),R.call(R["str"],v1138)),"] = {\"recv\", "),R.call(v849,R.get(v1142,R.num("2")),v1134)),"}"))
else
R.call(P["push_back"],v1131,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1136,"_cases["),R.call(R["str"],v1138)),"] = {\"send\", "),R.call(v849,R.get(v1142,R.num("1")),v1134)),", "),R.call(v849,R.get(v1142,R.num("2")),v1134)),"}"))
end
v1138 = R.assign(v1138,R.bin("+",v1138,R.num("1")))
end
end end
local v1143 = "false"
if v1139 then
v1143 = R.assign(v1143,"true")
end
R.call(P["push_back"],v1131,R.bin("+",R.bin("+",R.bin("+",v1136,"local _idx, _val = R.select(_cases, "),v1143),")"))
local v1144 = true
local v1145 = R.num("1")
for v1146 in R.iter(v1137) do
if true then
local v1147 = v1146

if R.bin("!=",R.get(v1147,R.num("0")),"default") then
if v1144 then
R.call(P["push_back"],v1131,R.bin("+",R.bin("+",R.bin("+",v1136,"if _idx == "),R.call(R["str"],v1145))," then"))
v1144 = R.assign(v1144,false)
else
R.call(P["push_back"],v1131,R.bin("+",R.bin("+",R.bin("+",v1136,"elseif _idx == "),R.call(R["str"],v1145))," then"))
end
if (R.bin("==",R.get(v1147,R.num("0")),"recv") and R.bin("!=",R.get(v1147,R.num("1")),"")) then
R.call(P["push_back"],v1131,R.bin("+",R.bin("+",R.bin("+",R.call(v845,R.bin("+",v1133,R.num("2"))),"local v_"),R.call(v827,R.get(v1147,R.num("1"))))," = (function(v) if v==nil then return R.None end return v end)(_val)"))
end
R.call(v850,v1131,R.get(v1147,R.num("3")),R.bin("+",v1133,R.num("2")),v1134)
v1145 = R.assign(v1145,R.bin("+",v1145,R.num("1")))
end
end end
if v1139 then
if v1144 then
R.call(v850,v1131,v1140,R.bin("+",v1133,R.num("1")),v1134)
else
R.call(P["push_back"],v1131,R.bin("+",v1136,"else"))
R.call(v850,v1131,v1140,R.bin("+",v1133,R.num("2")),v1134)
end
end
if (not v1144) then
R.call(P["push_back"],v1131,R.bin("+",v1136,"end"))
end
R.call(P["push_back"],v1131,R.bin("+",v1135,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_select") end)
v815["cg_select"] = v852
v853 = R.fn("cg_target_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1148 = R.patternArg(A,K,0,"node")
local v1149 = R.patternArg(A,K,1,"ctx")

do
local v1150 = R.get(v1148,R.num("0"))
if R.bin("==",v1150,"var") then
do return R.call(v849,v1148,v1149) end
end
if R.bin("==",v1150,"field") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v853,R.get(v1148,R.num("1")),v1149)),", R.atom("),R.call(v839,R.get(v1148,R.num("2")))),"))") end
end
if R.bin("==",v1150,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v853,R.get(v1148,R.num("1")),v1149)),", "),R.call(v849,R.get(v1148,R.num("2")),v1149)),")") end
end
R.call(v322["fail"],"unsupported assignment target")
do return "nil" end

end
return R.None
end end
error("no matching clause for cg_target_get") end)
v815["cg_target_get"] = v853
v854 = R.fn("cg_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1151 = R.patternArg(A,K,0,"lines")
local v1152 = R.patternArg(A,K,1,"node")
local v1153 = R.patternArg(A,K,2,"level")
local v1154 = R.patternArg(A,K,3,"ctx")

do
local v1155 = R.call(v845,v1153)
local v1156 = R.get(v1152,R.num("0"))
if R.bin("==",v1156,"decl") then
if R.bin("==",v1153,R.num("0")) then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1155,"v_"),R.call(v827,R.get(v1152,R.num("1"))))," = "),R.call(v849,R.get(v1152,R.num("2")),v1154)))
else
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1155,"local v_"),R.call(v827,R.get(v1152,R.num("1"))))," = "),R.call(v849,R.get(v1152,R.num("2")),v1154)))
end
elseif R.bin("==",v1156,"decl_typed") then
local v1157 = R.call(v681["type_encode"],R.get(v1152,R.num("2")),R.call(v826,v1154,R.num("9")),R.call(v826,v1154,R.num("7")))
local v1158 = R.call(v681["type_display"],R.get(v1152,R.num("2")),R.call(v826,v1154,R.num("9")),R.call(v826,v1154,R.num("7")))
local v1159 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",R.call(v849,R.get(v1152,R.num("3")),v1154)),","),R.call(v839,v1157)),",nil,"),R.call(v839,v1158)),")")
if R.bin("==",v1153,R.num("0")) then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1155,"v_"),R.call(v827,R.get(v1152,R.num("1"))))," = "),v1159))
else
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1155,"local v_"),R.call(v827,R.get(v1152,R.num("1"))))," = "),v1159))
end
elseif R.bin("==",v1156,"destructure") then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",v1155,"local _destructure = "),R.call(v849,R.get(v1152,R.num("2")),v1154)))
local v1160 = R.list()
local v1161 = R.call(v862,R.get(v1152,R.num("1")),"_destructure",v1160,v1154)
if R.bin("!=",R.get(v1161,R.num("0")),"true") then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1155,"if not ("),R.get(v1161,R.num("0"))),") then error("),R.call(v839,"pattern match failed")),") end"))
end
for v1162 in R.iter(R.get(v1161,R.num("1"))) do
if true then
local v1163 = v1162

R.call(P["push_back"],v1151,R.bin("+",v1155,v1163))
end end
elseif R.bin("==",v1156,"labeled") then
R.call(P["push_back"],v1151,R.bin("+",v1155,"do"))
R.call(P["push_back"],v1151,R.bin("+",v1155,"    local unused = (function()"))
local v1164 = R.call(v835,v1154,R.get(v1152,R.num("1")))
R.call(v850,v1151,R.get(v1152,R.num("2")),R.bin("+",v1153,R.num("2")),v1164)
R.call(P["push_back"],v1151,R.bin("+",v1155,"    end)()"))
R.call(P["push_back"],v1151,R.bin("+",v1155,"end"))
elseif R.bin("==",v1156,"break_label") then
if R.call(v836,v1154,R.get(v1152,R.num("1"))) then
R.call(P["push_back"],v1151,R.bin("+",v1155,"do return end"))
else
R.call(v322["fail"],R.bin("+","unknown break label ",R.get(v1152,R.num("1"))))
end
elseif R.bin("==",v1156,"assign") then
local v1165 = R.get(v1152,R.num("1"))
if R.bin("==",R.get(v1165,R.num("0")),"var") then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1155,"v_"),R.call(v827,R.get(v1165,R.num("1"))))," = "),R.call(v849,R.get(v1152,R.num("2")),v1154)))
elseif R.bin("==",R.get(v1165,R.num("0")),"index") then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1155,"R.set("),R.call(v853,R.get(v1165,R.num("1")),v1154)),", "),R.call(v849,R.get(v1165,R.num("2")),v1154)),", "),R.call(v849,R.get(v1152,R.num("2")),v1154)),")"))
elseif R.bin("==",R.get(v1165,R.num("0")),"field") then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1155,"R.set("),R.call(v853,R.get(v1165,R.num("1")),v1154)),", R.atom("),R.call(v839,R.get(v1165,R.num("2")))),"), "),R.call(v849,R.get(v1152,R.num("2")),v1154)),")"))
else
R.call(v322["fail"],"unsupported assignment target")
end
elseif R.bin("==",v1156,"expr") then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",v1155,"do local unused = "),R.call(v849,R.get(v1152,R.num("1")),v1154))," end"))
elseif R.bin("==",v1156,"return") then
local v1166 = R.call(v849,R.get(v1152,R.num("1")),v1154)
if R.bin(">",R.call(P["len"],R.call(v826,v1154,R.num("8"))),R.num("0")) then
local v1167 = R.call(v681["type_encode"],R.get(v1154,R.num("8")),R.call(v826,v1154,R.num("9")),R.call(v826,v1154,R.num("7")))
local v1168 = R.call(v681["type_display"],R.get(v1154,R.num("8")),R.call(v826,v1154,R.num("9")),R.call(v826,v1154,R.num("7")))
v1166 = R.assign(v1166,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",v1166),","),R.call(v839,v1167)),",G,"),R.call(v839,v1168)),")"))
end
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",v1155,"do return "),v1166)," end"))
elseif R.bin("==",v1156,"break") then
R.call(P["push_back"],v1151,R.bin("+",v1155,"do break end"))
elseif R.bin("==",v1156,"break_value") then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",v1155,"do _result = "),R.call(v849,R.get(v1152,R.num("1")),v1154)),"; break end"))
elseif R.bin("==",v1156,"send") then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1155,"R.send("),R.call(v849,R.get(v1152,R.num("1")),v1154)),", "),R.call(v849,R.get(v1152,R.num("2")),v1154)),")"))
elseif R.bin("==",v1156,"go") then
R.call(v851,v1151,R.get(v1152,R.num("1")),v1153,v1154)
elseif R.bin("==",v1156,"yield") then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",v1155,"emitValue("),R.call(v849,R.get(v1152,R.num("1")),v1154)),")"))
elseif R.bin("==",v1156,"select") then
R.call(v852,v1151,v1152,v1153,v1154)
elseif R.bin("==",v1156,"if") then
local v1169 = R.get(v1152,R.num("1"))
local v1170 = R.get(v1152,R.num("2"))
local v1171 = true
for v1172 in R.iter(v1169) do
if true then
local v1173 = v1172

if v1171 then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",v1155,"if "),R.call(v849,R.get(v1173,R.num("0")),v1154))," then"))
v1171 = R.assign(v1171,false)
else
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",v1155,"elseif "),R.call(v849,R.get(v1173,R.num("0")),v1154))," then"))
end
R.call(v850,v1151,R.get(v1173,R.num("1")),R.bin("+",v1153,R.num("1")),v1154)
end end
if R.bin(">",R.call(P["len"],v1170),R.num("0")) then
R.call(P["push_back"],v1151,R.bin("+",v1155,"else"))
R.call(v850,v1151,v1170,R.bin("+",v1153,R.num("1")),v1154)
end
R.call(P["push_back"],v1151,R.bin("+",v1155,"end"))
elseif R.bin("==",v1156,"while") then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",v1155,"while "),R.call(v849,R.get(v1152,R.num("1")),v1154))," do"))
R.call(v850,v1151,R.get(v1152,R.num("2")),R.bin("+",v1153,R.num("1")),v1154)
R.call(P["push_back"],v1151,R.bin("+",v1155,"end"))
elseif R.bin("==",v1156,"for") then
local v1174 = R.call(v849,R.get(v1152,R.num("2")),v1154)
if (R.bin(">",R.call(P["len"],v1152),R.num("4")) and R.get(v1152,R.num("4"))) then
v1174 = R.assign(v1174,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1174),")"))
end
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",v1155,"for _item in R.iter("),v1174),") do"))
local v1175 = R.list()
local v1176 = R.call(v862,R.get(v1152,R.num("1")),"_item",v1175,v1154)
if R.bin("!=",R.get(v1176,R.num("0")),"true") then
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",v1155,"    if "),R.get(v1176,R.num("0")))," then"))
for v1177 in R.iter(R.get(v1176,R.num("1"))) do
if true then
local v1178 = v1177

R.call(P["push_back"],v1151,R.bin("+",R.bin("+",v1155,"        "),v1178))
end end
R.call(v850,v1151,R.get(v1152,R.num("3")),R.bin("+",v1153,R.num("2")),v1154)
R.call(P["push_back"],v1151,R.bin("+",v1155,"    end"))
else
for v1179 in R.iter(R.get(v1176,R.num("1"))) do
if true then
local v1180 = v1179

R.call(P["push_back"],v1151,R.bin("+",R.bin("+",v1155,"    "),v1180))
end end
R.call(v850,v1151,R.get(v1152,R.num("3")),R.bin("+",v1153,R.num("1")),v1154)
end
R.call(P["push_back"],v1151,R.bin("+",v1155,"end"))
elseif (R.bin("==",v1156,"fun") or R.bin("==",v1156,"op")) then
if R.bin("==",R.get(v1152,R.num("0")),"fun") then
local v1181 = R.bin("+","v_",R.call(v827,R.get(v1152,R.num("1"))))
R.call(v821,R.get(v1154,R.num("5")),R.get(v1152,R.num("1")))
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",v1155,"local "),v1181))
R.call(v870,v1151,v1152,v1181,v1154)
end
elseif R.bin("==",v1156,"mod") then
local v1182 = R.call(v831,v1154,R.get(v1152,R.num("1")))
if R.bin("==",v1182,"") then
v1182 = R.assign(v1182,R.call(v833,v1154,"mod"))
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",v1155,"local "),v1182))
end
R.call(v830,v1154,R.get(v1152,R.num("1")),v1182)
R.call(P["push_back"],v1151,R.bin("+",v1155,"do"))
R.call(P["push_back"],v1151,R.bin("+",R.bin("+",R.bin("+",v1155,"    "),v1182)," = {__module=true}"))
local v1183 = R.list()
R.call(v824,R.get(v1152,R.num("2")),v1183)
local v1184 = R.call(v834,v1154,v1183)
R.set(v1184,R.num("12"),R.list())
R.call(v869,v1151,v1182,R.get(v1152,R.num("2")),R.bin("+",v1153,R.num("1")),v1184)
R.call(P["push_back"],v1151,R.bin("+",v1155,"end"))
elseif R.bin("==",v1156,"use") then
R.call(v868,R.get(v1152,R.num("1")),v1154)
elseif R.bin("==",v1156,"use_legacy") then
do return R["None"] end
elseif R.bin("==",v1156,"typedef") then
do return R["None"] end
else
R.call(v322["fail"],R.bin("+","unsupported statement ",v1156))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_stmt") end)
v815["cg_stmt"] = v854
v855 = R.fn("cg_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1185 = R.patternArg(A,K,0,"lines")
local v1186 = R.patternArg(A,K,1,"stmts")
local v1187 = R.patternArg(A,K,2,"level")
local v1188 = R.patternArg(A,K,3,"ctx")

do
local v1189 = R.num("0")
while R.bin("<",v1189,R.call(P["len"],v1186)) do
if (R.bin("==",v1189,R.bin("-",R.call(P["len"],v1186),R.num("1"))) and R.bin("==",R.get(R.get(v1186,v1189),R.num("0")),"expr")) then
R.call(P["push_back"],v1185,R.bin("+",R.bin("+",R.bin("+",R.call(v845,v1187),"do return "),R.call(v849,R.get(R.get(v1186,v1189),R.num("1")),v1188))," end"))
else
R.call(v854,v1185,R.get(v1186,v1189),v1187,v1188)
end
v1189 = R.assign(v1189,R.bin("+",v1189,R.num("1")))
end
R.call(P["push_back"],v1185,R.bin("+",R.call(v845,v1187),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_branch_body") end)
v815["cg_branch_body"] = v855
v856 = R.fn("cg_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1190 = R.patternArg(A,K,0,"node")
local v1191 = R.patternArg(A,K,1,"ctx")

do
local v1192 = R.list("(function()")
local v1193 = R.get(v1190,R.num("1"))
local v1194 = R.get(v1190,R.num("2"))
local v1195 = true
for v1196 in R.iter(v1193) do
if true then
local v1197 = v1196

if v1195 then
R.call(P["push_back"],v1192,R.bin("+",R.bin("+","    if ",R.call(v849,R.get(v1197,R.num("0")),v1191))," then"))
v1195 = R.assign(v1195,false)
else
R.call(P["push_back"],v1192,R.bin("+",R.bin("+","    elseif ",R.call(v849,R.get(v1197,R.num("0")),v1191))," then"))
end
R.call(v855,v1192,R.get(v1197,R.num("1")),R.num("2"),v1191)
end end
if R.bin(">",R.call(P["len"],v1194),R.num("0")) then
R.call(P["push_back"],v1192,"    else")
R.call(v855,v1192,v1194,R.num("2"),v1191)
end
R.call(P["push_back"],v1192,"    end")
R.call(P["push_back"],v1192,"    do return R.None end")
R.call(P["push_back"],v1192,"end)()")
do return R.call(P["join"],v1192,"\n") end

end
return R.None
end end
error("no matching clause for cg_if_expr") end)
v815["cg_if_expr"] = v856
v857 = R.fn("cg_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1198 = R.patternArg(A,K,0,"node")
local v1199 = R.patternArg(A,K,1,"ctx")

do
local v1200 = R.list("(function()")
local v1201 = R.get(v1198,R.num("1"))
local v1202 = R.call(v849,R.get(v1201,R.num("0")),v1199)
if R.bin(">",R.call(P["len"],v1201),R.num("1")) then
local v1203 = R.list()
for v1204 in R.iter(v1201) do
if true then
local v1205 = v1204

R.call(P["push_back"],v1203,R.call(v849,v1205,v1199))
end end
v1202 = R.assign(v1202,R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1203,", ")),")"))
end
R.call(P["push_back"],v1200,R.bin("+","    local _match_val = ",v1202))
for v1206 in R.iter(R.get(v1198,R.num("2"))) do
if true then
local v1207 = v1206

local v1208 = R.get(v1207,R.num("0"))
local v1209 = R.get(v1207,R.num("1"))
local v1210 = R.get(v1207,R.num("2"))
local v1211 = R.list()
local v1212 = R.call(v862,v1208,"_match_val",v1211,v1199)
local v1213 = R.get(v1212,R.num("0"))
local v1214 = R.get(v1212,R.num("1"))
R.call(P["push_back"],v1200,R.bin("+",R.bin("+","    if ",v1213)," then"))
for v1215 in R.iter(v1214) do
if true then
local v1216 = v1215

R.call(P["push_back"],v1200,R.bin("+","        ",v1216))
end end
if R.bin(">",R.call(P["len"],v1209),R.num("0")) then
R.call(P["push_back"],v1200,R.bin("+",R.bin("+","        if ",R.call(v849,R.get(v1209,R.num("0")),v1199))," then"))
R.call(v855,v1200,v1210,R.num("3"),v1199)
R.call(P["push_back"],v1200,"        end")
else
R.call(v855,v1200,v1210,R.num("2"),v1199)
end
R.call(P["push_back"],v1200,"    end")
end end
R.call(P["push_back"],v1200,"    do return R.None end")
R.call(P["push_back"],v1200,"end)()")
do return R.call(P["join"],v1200,"\n") end

end
return R.None
end end
error("no matching clause for cg_match_expr") end)
v815["cg_match_expr"] = v857
v858 = R.fn("cg_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1217 = R.patternArg(A,K,0,"node")
local v1218 = R.patternArg(A,K,1,"ctx")

do
local v1219 = R.list("(function()","    local _result = R.None")
local v1220 = R.get(v1217,R.num("1"))
local v1221 = R.get(v1217,R.num("2"))
local v1222 = R.get(v1217,R.num("3"))
local v1223 = R.get(v1217,R.num("4"))
local v1224 = R.get(v1217,R.num("5"))
if R.bin("==",v1220,"while") then
R.call(P["push_back"],v1219,R.bin("+",R.bin("+","    while ",R.call(v849,v1221,v1218))," do"))
R.call(v850,v1219,v1224,R.num("2"),v1218)
R.call(P["push_back"],v1219,"    end")
elseif R.bin("==",v1220,"loop") then
R.call(P["push_back"],v1219,"    while true do")
R.call(v850,v1219,v1224,R.num("2"),v1218)
R.call(P["push_back"],v1219,"    end")
else
local v1225 = R.call(v849,v1223,v1218)
if R.bin("==",v1220,"efor") then
v1225 = R.assign(v1225,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1225),")"))
end
R.call(P["push_back"],v1219,R.bin("+",R.bin("+","    for _item in R.iter(",v1225),") do"))
local v1226 = R.list()
local v1227 = R.call(v862,v1222,"_item",v1226,v1218)
local v1228 = R.get(v1227,R.num("0"))
local v1229 = R.get(v1227,R.num("1"))
if R.bin("!=",v1228,"true") then
R.call(P["push_back"],v1219,R.bin("+",R.bin("+","        if ",v1228)," then"))
for v1230 in R.iter(v1229) do
if true then
local v1231 = v1230

R.call(P["push_back"],v1219,R.bin("+","            ",v1231))
end end
R.call(v850,v1219,v1224,R.num("3"),v1218)
R.call(P["push_back"],v1219,"        end")
else
for v1232 in R.iter(v1229) do
if true then
local v1233 = v1232

R.call(P["push_back"],v1219,R.bin("+","        ",v1233))
end end
R.call(v850,v1219,v1224,R.num("2"),v1218)
end
R.call(P["push_back"],v1219,"    end")
end
R.call(P["push_back"],v1219,"    do return _result end")
R.call(P["push_back"],v1219,"end)()")
do return R.call(P["join"],v1219,"\n") end

end
return R.None
end end
error("no matching clause for cg_loop_expr") end)
v815["cg_loop_expr"] = v858
v859 = R.fn("seen_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"seen","name"},false,false) then
local v1234 = R.patternArg(A,K,0,"seen")
local v1235 = R.patternArg(A,K,1,"name")

do
for v1236 in R.iter(v1234) do
if true then
local v1237 = v1236

if R.bin("==",R.get(v1237,R.num("0")),v1235) then
do return R.get(v1237,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for seen_find") end)
v815["seen_find"] = v859
v860 = R.fn("unwrap_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1238 = R.patternArg(A,K,0,"pat")

do
if R.bin("==",R.get(v1238,R.num("0")),"pann") then
do return R.call(v860,R.get(v1238,R.num("1"))) end
end
do return v1238 end

end
return R.None
end end
error("no matching clause for unwrap_pattern") end)
v815["unwrap_pattern"] = v860
v861 = R.fn("pat_arg_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1239 = R.patternArg(A,K,0,"pat")

do
local v1240 = R.call(v860,v1239)
if R.bin("==",R.get(v1240,R.num("0")),"pvar") then
do return R.call(v839,R.get(v1240,R.num("1"))) end
end
do return "false" end

end
return R.None
end end
error("no matching clause for pat_arg_name") end)
v815["pat_arg_name"] = v861
v862 = R.fn("pat_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","val","seen","ctx"},false,false) then
local v1241 = R.patternArg(A,K,0,"pat")
local v1242 = R.patternArg(A,K,1,"val")
local v1243 = R.patternArg(A,K,2,"seen")
local v1244 = R.patternArg(A,K,3,"ctx")

do
local v1245 = R.get(v1241,R.num("0"))
if R.bin("==",v1245,"pann") then
local v1246 = R.call(v681["type_encode"],R.get(v1241,R.num("2")),R.call(v826,v1244,R.num("9")),R.call(v826,v1244,R.num("7")))
local v1247 = R.call(v862,R.get(v1241,R.num("1")),v1242,v1243,v1244)
local v1248 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternTyped(",v1242),", "),R.call(v839,v1246)),", G)")
if R.bin("!=",R.get(v1247,R.num("0")),"true") then
v1248 = R.assign(v1248,R.bin("+",R.bin("+",v1248," and "),R.get(v1247,R.num("0"))))
end
do return R.list(v1248,R.get(v1247,R.num("1"))) end
end
if R.bin("==",v1245,"pwild") then
do return R.list("true",R.list()) end
end
if R.bin("==",v1245,"pvar") then
local v1249 = R.get(v1241,R.num("1"))
local v1250 = R.call(v859,v1243,v1249)
if R.bin("!=",v1250,"") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1242),", "),v1250),")"),R.list()) end
end
R.call(P["push_back"],v1243,R.list(v1249,v1242))
do return R.list("true",R.list(R.bin("+",R.bin("+",R.bin("+","local v_",R.call(v827,v1249))," = "),v1242))) end
end
if R.bin("==",v1245,"plit") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1242),", "),R.call(v849,R.get(v1241,R.num("1")),v1244)),")"),R.list()) end
end
if R.bin("==",v1245,"pprefix") then
local v1251 = R.call(v849,R.get(v1241,R.num("1")),v1244)
local v1252 = R.call(v862,R.get(v1241,R.num("2")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternAfter(",v1242),", "),v1251),")"),v1243,v1244)
local v1253 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternPrefix(",v1242),", "),v1251),")")
if R.bin("!=",R.get(v1252,R.num("0")),"true") then
v1253 = R.assign(v1253,R.bin("+",R.bin("+",v1253," and "),R.get(v1252,R.num("0"))))
end
do return R.list(v1253,R.get(v1252,R.num("1"))) end
end
if R.bin("==",v1245,"plist") then
local v1254 = R.get(v1241,R.num("1"))
local v1255 = R.get(v1241,R.num("2"))
local v1256 = R.list()
local v1257 = R.list()
if R.bin(">",R.call(P["len"],v1255),R.num("0")) then
R.call(P["push_back"],v1256,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternList(",v1242),", "),R.call(R["str"],R.call(P["len"],v1254))),")"))
else
R.call(P["push_back"],v1256,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1242),", "),R.call(v839,"List")),", "),R.call(R["str"],R.call(P["len"],v1254))),")"))
end
R.call(P["push_back"],v1256,R.bin("+",R.bin("+","R.patternShape(",v1242),", false)"))
local v1258 = R.num("0")
for v1259 in R.iter(v1254) do
if true then
local v1260 = v1259

local v1261 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1242),", "),R.call(R["str"],v1258)),")")
local v1262 = R.call(v862,v1260,v1261,v1243,v1244)
if R.bin("!=",R.get(v1262,R.num("0")),"true") then
R.call(P["push_back"],v1256,R.get(v1262,R.num("0")))
end
for v1263 in R.iter(R.get(v1262,R.num("1"))) do
if true then
local v1264 = v1263

R.call(P["push_back"],v1257,v1264)
end end
v1258 = R.assign(v1258,R.bin("+",v1258,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1255),R.num("0")) then
local v1265 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternRest(",v1242),", "),R.call(R["str"],R.call(P["len"],v1254))),")")
local v1266 = R.call(v862,R.get(v1255,R.num("0")),v1265,v1243,v1244)
if R.bin("!=",R.get(v1266,R.num("0")),"true") then
R.call(P["push_back"],v1256,R.get(v1266,R.num("0")))
end
for v1267 in R.iter(R.get(v1266,R.num("1"))) do
if true then
local v1268 = v1267

R.call(P["push_back"],v1257,v1268)
end end
end
do return R.list(R.call(P["join"],v1256," and "),v1257) end
end
if (R.bin("==",v1245,"ptag") or R.bin("==",v1245,"ptuple")) then
local v1269 = "Tuple"
local v1270 = false
if R.bin("==",v1245,"ptag") then
v1269 = R.assign(v1269,R.get(v1241,R.num("1")))
v1270 = R.assign(v1270,true)
end
local v1271 = R.get(v1241,R.num("1"))
if R.bin("==",v1245,"ptag") then
v1271 = R.assign(v1271,R.get(v1241,R.num("2")))
end
local v1272 = R.list()
local v1273 = R.list()
R.call(P["push_back"],v1272,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1242),", "),R.call(v839,v1269)),", "),R.call(R["str"],R.call(P["len"],v1271))),")"))
if v1270 then
R.call(P["push_back"],v1272,R.bin("+",R.bin("+","R.patternShape(",v1242),", true)"))
else
R.call(P["push_back"],v1272,R.bin("+",R.bin("+","R.patternShape(",v1242),", false)"))
end
local v1274 = R.num("0")
for v1275 in R.iter(v1271) do
if true then
local v1276 = v1275

local v1277 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1242),", "),R.call(R["str"],v1274)),")")
local v1278 = R.call(v862,v1276,v1277,v1243,v1244)
if R.bin("!=",R.get(v1278,R.num("0")),"true") then
R.call(P["push_back"],v1272,R.get(v1278,R.num("0")))
end
for v1279 in R.iter(R.get(v1278,R.num("1"))) do
if true then
local v1280 = v1279

R.call(P["push_back"],v1273,v1280)
end end
v1274 = R.assign(v1274,R.bin("+",v1274,R.num("1")))
end end
do return R.list(R.call(P["join"],v1272," and "),v1273) end
end
if R.bin("==",v1245,"pmap") then
local v1281 = R.get(v1241,R.num("1"))
local v1282 = R.get(v1241,R.num("2"))
local v1283 = R.get(v1241,R.num("3"))
local v1284 = R.list()
local v1285 = R.list()
R.call(P["push_back"],v1284,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternMap(",v1242),", "),R.call(v839,v1281)),")"))
local v1286 = R.num("0")
while R.bin("<",v1286,R.call(P["len"],v1282)) do
local v1287 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1242),", "),R.call(v849,R.get(v1282,v1286),v1244)),")")
R.call(P["push_back"],v1284,R.bin("+",v1287," ~= nil"))
local v1288 = R.call(v862,R.get(v1283,v1286),v1287,v1243,v1244)
if R.bin("!=",R.get(v1288,R.num("0")),"true") then
R.call(P["push_back"],v1284,R.get(v1288,R.num("0")))
end
for v1289 in R.iter(R.get(v1288,R.num("1"))) do
if true then
local v1290 = v1289

R.call(P["push_back"],v1285,v1290)
end end
v1286 = R.assign(v1286,R.bin("+",v1286,R.num("1")))
end
do return R.list(R.call(P["join"],v1284," and "),v1285) end
end
do return R.list("true",R.list()) end

end
return R.None
end end
error("no matching clause for pat_code") end)
v815["pat_code"] = v862
v863 = R.fn("stmts_have_yield",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1291 = R.patternArg(A,K,0,"stmts")

do
for v1292 in R.iter(v1291) do
if true then
local v1293 = v1292

local v1294 = R.get(v1293,R.num("0"))
if R.bin("==",v1294,"yield") then
do return true end
end
if R.bin("==",v1294,"if") then
for v1295 in R.iter(R.get(v1293,R.num("1"))) do
if true then
local v1296 = v1295

if R.call(v863,R.get(v1296,R.num("1"))) then
do return true end
end
end end
if R.call(v863,R.get(v1293,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1294,"while") then
if R.call(v863,R.get(v1293,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1294,"for") then
if R.call(v863,R.get(v1293,R.num("3"))) then
do return true end
end
elseif R.bin("==",v1294,"labeled") then
if R.call(v863,R.get(v1293,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1294,"select") then
for v1297 in R.iter(R.get(v1293,R.num("1"))) do
if true then
local v1298 = v1297

if (R.bin("==",R.get(v1298,R.num("0")),"recv") or R.bin("==",R.get(v1298,R.num("0")),"send")) then
if R.call(v863,R.get(v1298,R.num("3"))) then
do return true end
end
elseif R.call(v863,R.get(v1298,R.num("1"))) then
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
v815["stmts_have_yield"] = v863
v864 = R.fn("cg_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","clause","level","ctx"},false,false) then
local v1299 = R.patternArg(A,K,0,"lines")
local v1300 = R.patternArg(A,K,1,"clause")
local v1301 = R.patternArg(A,K,2,"level")
local v1302 = R.patternArg(A,K,3,"ctx")

do
local v1303 = R.get(v1300,R.num("0"))
local v1304 = R.get(v1300,R.num("2"))
local v1305 = R.get(v1300,R.num("3"))
local v1306 = R.list()
local v1307 = R.list()
if R.bin(">",R.call(P["len"],v1300),R.num("6")) then
v1306 = R.assign(v1306,R.get(v1300,R.num("6")))
end
if R.bin(">",R.call(P["len"],v1300),R.num("7")) then
v1307 = R.assign(v1307,R.get(v1300,R.num("7")))
end
local v1308 = R.list()
for v1309 in R.iter(v1303) do
if true then
local v1310 = v1309

R.call(P["push_back"],v1308,R.call(v861,v1310))
end end
local v1311 = R.bin("+",R.bin("+","{",R.call(P["join"],v1308,", ")),"}")
local v1312 = R.list()
local v1313 = R.list()
local v1314 = R.list()
local v1315 = "false"
if R.bin(">",R.call(P["len"],v1306),R.num("0")) then
v1315 = R.assign(v1315,"true")
end
local v1316 = "false"
if R.bin(">",R.call(P["len"],v1307),R.num("0")) then
v1316 = R.assign(v1316,"true")
end
R.call(P["push_back"],v1312,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1311),","),v1315),","),v1316),")"))
local v1317 = R.num("0")
for v1318 in R.iter(v1303) do
if true then
local v1319 = v1318

local v1320 = R.call(v861,v1319)
local v1321 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1317)),", "),v1320),")")
local v1322 = R.call(v862,v1319,v1321,v1314,v1302)
if R.bin("!=",R.get(v1322,R.num("0")),"true") then
R.call(P["push_back"],v1312,R.get(v1322,R.num("0")))
end
for v1323 in R.iter(R.get(v1322,R.num("1"))) do
if true then
local v1324 = v1323

R.call(P["push_back"],v1313,v1324)
end end
v1317 = R.assign(v1317,R.bin("+",v1317,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1306),R.num("0")) then
local v1325 = R.call(v862,v1306,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1303))),")"),v1314,v1302)
if R.bin("!=",R.get(v1325,R.num("0")),"true") then
R.call(P["push_back"],v1312,R.get(v1325,R.num("0")))
end
for v1326 in R.iter(R.get(v1325,R.num("1"))) do
if true then
local v1327 = v1326

R.call(P["push_back"],v1313,v1327)
end end
end
if R.bin(">",R.call(P["len"],v1307),R.num("0")) then
local v1328 = R.call(v862,v1307,R.bin("+",R.bin("+","R.patternKeys(K,",v1311),")"),v1314,v1302)
if R.bin("!=",R.get(v1328,R.num("0")),"true") then
R.call(P["push_back"],v1312,R.get(v1328,R.num("0")))
end
for v1329 in R.iter(R.get(v1328,R.num("1"))) do
if true then
local v1330 = v1329

R.call(P["push_back"],v1313,v1330)
end end
end
local v1331 = R.call(v845,v1301)
local v1332 = R.call(v845,R.bin("+",v1301,R.num("1")))
local v1333 = R.call(v845,R.bin("+",v1301,R.num("2")))
R.call(P["push_back"],v1299,R.bin("+",v1331,"do"))
R.call(P["push_back"],v1299,R.bin("+",v1332,"local G={}"))
R.call(P["push_back"],v1299,R.bin("+",R.bin("+",R.bin("+",v1332,"if "),R.call(P["join"],v1312," and "))," then"))
for v1334 in R.iter(v1313) do
if true then
local v1335 = v1334

R.call(P["push_back"],v1299,R.bin("+",v1333,v1335))
end end
if R.call(v863,v1305) then
if R.bin(">",R.call(P["len"],v1304),R.num("0")) then
R.call(P["push_back"],v1299,R.bin("+",R.bin("+",R.bin("+",v1333,"if "),R.call(v849,R.get(v1304,R.num("0")),v1302))," then"))
R.call(P["push_back"],v1299,R.bin("+",R.call(v845,R.bin("+",v1301,R.num("3"))),"return R.generator(function(emitValue)"))
R.call(v850,v1299,v1305,R.bin("+",v1301,R.num("4")),v1302)
R.call(P["push_back"],v1299,R.bin("+",R.call(v845,R.bin("+",v1301,R.num("3"))),"end)"))
R.call(P["push_back"],v1299,R.bin("+",v1333,"end"))
R.call(P["push_back"],v1299,R.bin("+",v1333,"do return R.None end"))
else
R.call(P["push_back"],v1299,R.bin("+",v1333,"return R.generator(function(emitValue)"))
R.call(v850,v1299,v1305,R.bin("+",v1301,R.num("3")),v1302)
R.call(P["push_back"],v1299,R.bin("+",v1333,"end)"))
end
elseif R.bin(">",R.call(P["len"],v1304),R.num("0")) then
R.call(P["push_back"],v1299,R.bin("+",R.bin("+",R.bin("+",v1333,"if "),R.call(v849,R.get(v1304,R.num("0")),v1302))," then"))
R.call(v850,v1299,v1305,R.bin("+",v1301,R.num("3")),v1302)
R.call(P["push_back"],v1299,R.bin("+",R.call(v845,R.bin("+",v1301,R.num("3"))),"do return R.None end"))
R.call(P["push_back"],v1299,R.bin("+",v1333,"end"))
else
R.call(v850,v1299,v1305,R.bin("+",v1301,R.num("2")),v1302)
R.call(P["push_back"],v1299,R.bin("+",v1333,"do return R.None end"))
end
R.call(P["push_back"],v1299,R.bin("+",v1332,"end"))
R.call(P["push_back"],v1299,R.bin("+",v1331,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_clause") end)
v815["cg_clause"] = v864
v865 = R.fn("cg_wrappers",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","name","clause","level","ctx"},false,false) then
local v1336 = R.patternArg(A,K,0,"lines")
local v1337 = R.patternArg(A,K,1,"name")
local v1338 = R.patternArg(A,K,2,"clause")
local v1339 = R.patternArg(A,K,3,"level")
local v1340 = R.patternArg(A,K,4,"ctx")

do
local v1341 = R.get(v1338,R.num("0"))
local v1342 = R.get(v1338,R.num("1"))
local v1343 = R.call(P["len"],v1341)
local v1344 = R.neg(R.num("1"))
local v1345 = R.num("0")
while R.bin("<",v1345,v1343) do
if (R.bin(">",R.call(P["len"],R.get(v1342,v1345)),R.num("0")) and R.bin("<",v1344,R.num("0"))) then
v1344 = R.assign(v1344,v1345)
end
v1345 = R.assign(v1345,R.bin("+",v1345,R.num("1")))
end
if R.bin("<",v1344,R.num("0")) then
do return R["None"] end
end
local v1346 = v1344
while R.bin("<",v1346,v1343) do
local v1347 = R.list()
local v1348 = R.num("0")
while R.bin("<",v1348,v1346) do
R.call(P["push_back"],v1347,R.call(v861,R.get(v1341,v1348)))
v1348 = R.assign(v1348,R.bin("+",v1348,R.num("1")))
end
local v1349 = R.bin("+",R.bin("+","{",R.call(P["join"],v1347,", ")),"}")
local v1350 = R.list()
local v1351 = R.list()
local v1352 = R.list()
R.call(P["push_back"],v1350,R.bin("+",R.bin("+","R.patternArgs(A,K,",v1349),",false,false)"))
v1348 = R.assign(v1348,R.num("0"))
while R.bin("<",v1348,v1346) do
local v1353 = R.call(v861,R.get(v1341,v1348))
local v1354 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1348)),", "),v1353),")")
local v1355 = R.call(v862,R.get(v1341,v1348),v1354,v1352,v1340)
if R.bin("!=",R.get(v1355,R.num("0")),"true") then
R.call(P["push_back"],v1350,R.get(v1355,R.num("0")))
end
for v1356 in R.iter(R.get(v1355,R.num("1"))) do
if true then
local v1357 = v1356

R.call(P["push_back"],v1351,v1357)
end end
v1348 = R.assign(v1348,R.bin("+",v1348,R.num("1")))
end
local v1358 = R.call(v845,v1339)
local v1359 = R.call(v845,R.bin("+",v1339,R.num("1")))
local v1360 = R.call(v845,R.bin("+",v1339,R.num("2")))
R.call(P["push_back"],v1336,R.bin("+",v1358,"do"))
R.call(P["push_back"],v1336,R.bin("+",v1359,"local G={}"))
R.call(P["push_back"],v1336,R.bin("+",R.bin("+",R.bin("+",v1359,"if "),R.call(P["join"],v1350," and "))," then"))
for v1361 in R.iter(v1351) do
if true then
local v1362 = v1361

R.call(P["push_back"],v1336,R.bin("+",v1360,v1362))
end end
local v1363 = R.list()
v1348 = R.assign(v1348,R.num("0"))
while R.bin("<",v1348,v1346) do
local v1364 = R.call(v861,R.get(v1341,v1348))
R.call(P["push_back"],v1363,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1348)),", "),v1364),")"))
v1348 = R.assign(v1348,R.bin("+",v1348,R.num("1")))
end
local v1365 = v1346
while R.bin("<",v1365,v1343) do
local v1366 = R.call(v860,R.get(v1341,v1365))
if R.bin("!=",R.get(v1366,R.num("0")),"pvar") then
R.call(v322["fail"],"default parameter must be a simple name")
end
local v1367 = R.get(v1366,R.num("1"))
local v1368 = R.call(v849,R.get(R.get(v1342,v1365),R.num("0")),v1340)
R.call(P["push_back"],v1336,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1360,"local v_"),R.call(v827,v1367))," = "),v1368))
R.call(P["push_back"],v1363,R.bin("+","v_",R.call(v827,v1367)))
v1365 = R.assign(v1365,R.bin("+",v1365,R.num("1")))
end
local v1369 = R.bin("+","R.call(",v1337)
if R.bin(">",R.call(P["len"],v1363),R.num("0")) then
v1369 = R.assign(v1369,R.bin("+",R.bin("+",v1369,", "),R.call(P["join"],v1363,", ")))
end
v1369 = R.assign(v1369,R.bin("+",v1369,")"))
R.call(P["push_back"],v1336,R.bin("+",R.bin("+",R.bin("+",v1360,"do return "),v1369)," end"))
R.call(P["push_back"],v1336,R.bin("+",v1359,"end"))
R.call(P["push_back"],v1336,R.bin("+",v1358,"end"))
v1346 = R.assign(v1346,R.bin("+",v1346,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_wrappers") end)
v815["cg_wrappers"] = v865
v866 = R.fn("collect_aliases",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1370 = R.patternArg(A,K,0,"stmts")

do
local v1371 = R.list()
for v1372 in R.iter(v1370) do
if true then
local v1373 = v1372

if R.bin("==",R.get(v1373,R.num("0")),"typedef") then
R.call(P["push_back"],v1371,R.list(R.get(v1373,R.num("1")),R.get(v1373,R.num("2")),R.call(v681["normalize_type_tokens"],R.get(v1373,R.num("3")))))
end
end end
do return v1371 end

end
return R.None
end end
error("no matching clause for collect_aliases") end)
v815["collect_aliases"] = v866
v867 = R.fn("clause_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","clause"},false,false) then
local v1374 = R.patternArg(A,K,0,"ctx")
local v1375 = R.patternArg(A,K,1,"clause")

do
local v1376 = R.list()
for v1377 in R.iter(R.get(v1375,R.num("0"))) do
if true then
local v1378 = v1377

R.call(v822,v1378,v1376)
end end
for v1379 in R.iter(R.get(v1375,R.num("1"))) do
if true then
local v1380 = v1379

if R.bin(">",R.call(P["len"],v1380),R.num("0")) then
R.call(v823,R.get(v1380,R.num("0")),v1376)
end
end end
R.call(v824,R.get(v1375,R.num("3")),v1376)
local v1381 = R.call(v834,v1374,v1376)
if R.bin(">",R.call(P["len"],v1375),R.num("5")) then
R.set(v1381,R.num("7"),R.get(v1375,R.num("5")))
else
R.set(v1381,R.num("7"),R.list())
end
if R.bin(">",R.call(P["len"],v1375),R.num("4")) then
R.set(v1381,R.num("8"),R.get(v1375,R.num("4")))
else
R.set(v1381,R.num("8"),R.list())
end
do return v1381 end

end
return R.None
end end
error("no matching clause for clause_ctx") end)
v815["clause_ctx"] = v867
v868 = R.fn("resolve_use_segments",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"segments","ctx"},false,false) then
local v1382 = R.patternArg(A,K,0,"segments")
local v1383 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1382),R.num("0")) then
do return R["None"] end
end
local v1384 = R.get(R.get(v1382,R.num("0")),R.num("1"))
local v1385 = ""
if R.bin("==",v1384,"FunTools") then
v1385 = R.assign(v1385,"R[\"FunTools\"]")
else
v1385 = R.assign(v1385,R.call(v829,v1383,v1384))
if R.bin("==",v1385,"") then
R.call(v322["fail"],R.bin("+","unknown module ",v1384))
end
end
if (R.bin("==",R.call(P["len"],v1382),R.num("1")) and R.bin("!=",v1384,"FunTools")) then
do return R["None"] end
end
local v1386 = R.num("1")
while R.bin("<",v1386,R.call(P["len"],v1382)) do
local v1387 = R.get(v1382,v1386)
local v1388 = R.get(v1387,R.num("0"))
if R.bin("==",v1388,"name") then
if R.bin("==",v1386,R.bin("-",R.call(P["len"],v1382),R.num("1"))) then
R.call(v830,v1383,R.get(v1387,R.num("1")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1385),", "),R.call(v839,R.get(v1387,R.num("1")))),")"))
else
v1385 = R.assign(v1385,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1385),", "),R.call(v839,R.get(v1387,R.num("1")))),")"))
end
elseif R.bin("==",v1388,"group") then
for v1389 in R.iter(R.get(v1387,R.num("1"))) do
if true then
local v1390 = v1389

R.call(v830,v1383,v1390,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1385),", "),R.call(v839,v1390)),")"))
end end
elseif R.bin("==",v1388,"all") then
R.call(v322["fail"],R.bin("+","use ... is not supported for module ",v1384))
end
v1386 = R.assign(v1386,R.bin("+",v1386,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_use_segments") end)
v815["resolve_use_segments"] = v868
v869 = R.fn("cg_module_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","table_var","body","level","ctx"},false,false) then
local v1391 = R.patternArg(A,K,0,"lines")
local v1392 = R.patternArg(A,K,1,"table_var")
local v1393 = R.patternArg(A,K,2,"body")
local v1394 = R.patternArg(A,K,3,"level")
local v1395 = R.patternArg(A,K,4,"ctx")

do
local v1396 = R.call(v845,v1394)
local v1397 = R.list()
for v1398 in R.iter(v1393) do
if true then
local v1399 = v1398

if R.bin("==",R.get(v1399,R.num("0")),"fun") then
local v1400 = R.call(v833,v1395,"fn")
R.call(v830,v1395,R.get(v1399,R.num("1")),v1400)
R.call(P["push_back"],v1397,R.bin("+","local ",v1400))
elseif R.bin("==",R.get(v1399,R.num("0")),"mod") then
local v1401 = R.call(v833,v1395,"mod")
R.call(v830,v1395,R.get(v1399,R.num("1")),v1401)
R.call(v832,v1395,R.get(v1399,R.num("1")),v1401)
R.call(P["push_back"],v1397,R.bin("+","local ",v1401))
end
end end
local v1402 = R.call(v825,R.call(v826,v1395,R.num("9")))
for v1403 in R.iter(R.call(v866,v1393)) do
if true then
local v1404 = v1403

R.call(P["push_back"],v1402,v1404)
end end
R.set(v1395,R.num("9"),v1402)
for v1405 in R.iter(v1393) do
if true then
local v1406 = v1405

if R.bin("==",R.get(v1406,R.num("0")),"use") then
R.call(v868,R.get(v1406,R.num("1")),v1395)
end
end end
for v1407 in R.iter(v1397) do
if true then
local v1408 = v1407

R.call(P["push_back"],v1391,R.bin("+",v1396,v1408))
end end
for v1409 in R.iter(v1393) do
if true then
local v1410 = v1409

local v1411 = R.get(v1410,R.num("0"))
if R.bin("==",v1411,"fun") then
local v1412 = R.call(v829,v1395,R.get(v1410,R.num("1")))
R.call(v870,v1391,v1410,v1412,v1395)
if (not R.call(v828,R.get(v1410,R.num("1")))) then
R.call(P["push_back"],v1391,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1396,v1392),"["),R.call(v839,R.get(v1410,R.num("1")))),"] = "),v1412))
end
elseif R.bin("==",v1411,"mod") then
R.call(v854,v1391,v1410,v1394,v1395)
local v1413 = R.call(v829,v1395,R.get(v1410,R.num("1")))
if (not R.call(v828,R.get(v1410,R.num("1")))) then
R.call(P["push_back"],v1391,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1396,v1392),"["),R.call(v839,R.get(v1410,R.num("1")))),"] = "),v1413))
end
elseif (R.bin("==",v1411,"use") or R.bin("==",v1411,"typedef")) then
do local unused = R["None"] end
elseif (R.bin("==",v1411,"decl") or R.bin("==",v1411,"decl_typed")) then
R.call(v854,v1391,v1410,v1394,v1395)
if (not R.call(v828,R.get(v1410,R.num("1")))) then
R.call(P["push_back"],v1391,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1396,v1392),"["),R.call(v839,R.get(v1410,R.num("1")))),"] = v_"),R.call(v827,R.get(v1410,R.num("1")))))
end
elseif R.bin("==",v1411,"assign") then
R.call(v854,v1391,v1410,v1394,v1395)
if (R.bin("==",R.get(R.get(v1410,R.num("1")),R.num("0")),"var") and (not R.call(v828,R.get(R.get(v1410,R.num("1")),R.num("1"))))) then
R.call(P["push_back"],v1391,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1396,v1392),"["),R.call(v839,R.get(R.get(v1410,R.num("1")),R.num("1")))),"] = v_"),R.call(v827,R.get(R.get(v1410,R.num("1")),R.num("1")))))
end
else
R.call(v854,v1391,v1410,v1394,v1395)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_module_body") end)
v815["cg_module_body"] = v869
v870 = R.fn("cg_fun_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","target","ctx"},false,false) then
local v1414 = R.patternArg(A,K,0,"lines")
local v1415 = R.patternArg(A,K,1,"node")
local v1416 = R.patternArg(A,K,2,"target")
local v1417 = R.patternArg(A,K,3,"ctx")

do
local v1418 = R.get(v1415,R.num("1"))
local v1419 = R.get(v1415,R.num("2"))
local v1420 = v1416
R.call(P["push_back"],v1414,R.bin("+",R.bin("+",R.bin("+",v1420," = R.fn("),R.call(v839,v1418)),", function(...) local A,K=R.args(...)"))
for v1421 in R.iter(v1419) do
if true then
local v1422 = v1421

local v1423 = R.call(v867,v1417,v1422)
R.call(v864,v1414,v1422,R.num("1"),v1423)
end end
for v1424 in R.iter(v1419) do
if true then
local v1425 = v1424

local v1426 = R.call(v867,v1417,v1425)
R.call(v865,v1414,v1420,v1425,R.num("1"),v1426)
end end
R.call(P["push_back"],v1414,R.bin("+",R.bin("+","    error(",R.call(v839,R.bin("+","no matching clause for ",v1418))),")"))
R.call(P["push_back"],v1414,"end)")
if (R.bin(">",R.call(P["len"],v1415),R.num("4")) and R.bin("!=",R.get(v1415,R.num("4")),"")) then
R.call(P["push_back"],v1414,R.bin("+",R.bin("+",v1416,"[R.atom(\"doc\")] = "),R.call(v839,R.get(v1415,R.num("4")))))
end
if R.bin(">",R.call(P["len"],v1415),R.num("3")) then
local v1427 = R.get(v1415,R.num("3"))
local v1428 = R.bin("-",R.call(P["len"],v1427),R.num("1"))
while R.bin(">=",v1428,R.num("0")) do
R.call(P["push_back"],v1414,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1416," = R.call("),R.call(v849,R.get(v1427,v1428),v1417)),", "),v1416),")"))
v1428 = R.assign(v1428,R.bin("-",v1428,R.num("1")))
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun_target") end)
v815["cg_fun_target"] = v870
v871 = R.fn("cg_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","prefix","ctx"},false,false) then
local v1429 = R.patternArg(A,K,0,"lines")
local v1430 = R.patternArg(A,K,1,"node")
local v1431 = R.patternArg(A,K,2,"prefix")
local v1432 = R.patternArg(A,K,3,"ctx")

do
R.call(v870,v1429,v1430,R.bin("+",v1431,R.get(v1430,R.num("1"))),v1432)
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun") end)
v815["cg_fun"] = v871
v872 = R.fn("gen_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","ctx"},false,false) then
local v1433 = R.patternArg(A,K,0,"stmts")
local v1434 = R.patternArg(A,K,1,"ctx")

do
R.set(v1434,R.num("0"),R.list())
for v1435 in R.iter(v1433) do
if true then
local v1436 = v1435

if R.bin("==",R.get(v1436,R.num("0")),"fun") then
R.call(P["push_back"],R.get(v1434,R.num("0")),R.get(v1436,R.num("1")))
end
end end
R.set(v1434,R.num("4"),R.list())
R.set(v1434,R.num("5"),R.list())
R.set(v1434,R.num("7"),R.list())
R.set(v1434,R.num("8"),R.list())
R.set(v1434,R.num("9"),R.list())
local v1437 = R.list()
local v1438 = R.list()
for v1439 in R.iter(R.get(v1434,R.num("3"))) do
if true then
local v1440 = v1439

R.call(P["push_back"],v1438,R.list("mod",R.get(v1440,R.num("0")),R.get(v1440,R.num("1"))))
local v1441 = R.call(v833,v1434,"mod")
R.call(v832,v1434,R.get(v1440,R.num("0")),v1441)
R.call(v830,v1434,R.get(v1440,R.num("0")),v1441)
R.call(P["push_back"],v1437,R.bin("+","local ",v1441))
end end
for v1442 in R.iter(v1438) do
if true then
local v1443 = v1442

R.call(v854,v1437,v1443,R.num("0"),v1434)
end end
local v1444 = R.list()
for v1445 in R.iter(v1433) do
if true then
local v1446 = v1445

if (R.bin("==",R.get(v1446,R.num("0")),"decl") or R.bin("==",R.get(v1446,R.num("0")),"decl_typed")) then
R.call(v821,v1444,R.get(v1446,R.num("1")))
elseif R.bin("==",R.get(v1446,R.num("0")),"destructure") then
R.call(v822,R.get(v1446,R.num("1")),v1444)
end
end end
for v1447 in R.iter(v1444) do
if true then
local v1448 = v1447

R.call(P["push_back"],v1437,R.bin("+","local v_",R.call(v827,v1448)))
end end
for v1449 in R.iter(v1433) do
if true then
local v1450 = v1449

if (R.bin("==",R.get(v1450,R.num("0")),"mod") and R.bin("==",R.call(v831,v1434,R.get(v1450,R.num("1"))),"")) then
local v1451 = R.call(v833,v1434,"mod")
R.call(v832,v1434,R.get(v1450,R.num("1")),v1451)
R.call(v830,v1434,R.get(v1450,R.num("1")),v1451)
R.call(P["push_back"],v1437,R.bin("+","local ",v1451))
end
end end
R.set(v1434,R.num("9"),R.call(v866,v1433))
R.set(v1434,R.num("5"),R.list())
R.call(v824,v1433,R.get(v1434,R.num("5")))
for v1452 in R.iter(v1444) do
if true then
local v1453 = v1452

R.call(v821,R.get(v1434,R.num("5")),v1453)
end end
for v1454 in R.iter(v1433) do
if true then
local v1455 = v1454

if R.bin("==",R.get(v1455,R.num("0")),"use") then
R.call(v868,R.get(v1455,R.num("1")),v1434)
end
end end
for v1456 in R.iter(v1433) do
if true then
local v1457 = v1456

if R.bin("==",R.get(v1457,R.num("0")),"fun") then
R.call(v871,v1437,v1457,"simp_",v1434)
elseif R.bin("==",R.get(v1457,R.num("0")),"op") then
R.call(v870,v1437,v1457,R.bin("+",R.bin("+","R.ops[",R.call(v839,R.get(v1457,R.num("1")))),"]"),v1434)
else
R.call(v854,v1437,v1457,R.num("0"),v1434)
end
end end
do return R.call(P["join"],v1437,"\n") end

end
return R.None
end end
error("no matching clause for gen_program") end)
v815["gen_program"] = v872
end
local v1458 = {__module=true}
do
local v1459
v1459 = R.fn("runtime_bundle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","local R = {}\ndo\nlocal unpack = table.unpack or unpack\nlocal function pack(...) return {n = select('#', ...), ...} end\nlocal atoms = {}\nfunction R.atom(name)\n    if not atoms[name] then atoms[name] = {kind='Atom', name=name} end\n    return atoms[name]\nend\nfunction R.list(...) return {kind='List', ...} end\nfunction R.tuple(...) return {kind='Tuple', ...} end\nR.None = {kind='None', tag=true}\nfunction R.tag(name, ...)\n    if name == 'None' and select('#', ...) == 0 then return R.None end\n    return {kind=name, tag=true, ...}\nend\nfunction R.Ok(...) return R.tag('Ok', ...) end\nfunction R.Err(...) return R.tag('Err', ...) end\nfunction R.Some(...) return R.tag('Some', ...) end\n\n-- Numeric hooks are installed by the next chunk, not at runtime initialization.\nlocal function numeric(v) return R.numeric and R.numeric(v) or type(v)=='number' end\nlocal function less(a,b)\n    if R.compare and numeric(a) and numeric(b) then return R.compare(a,b)<0 end\n    return a<b\nend\nlocal function add(a,b)\n    if R.arith and numeric(a) and numeric(b) then return R.arith('+',a,b) end\n    return a+b\nend\nlocal function key(k)\n    if numeric(k) then return 'n' .. (R.numberKey and R.numberKey(k) or tostring(k)) end\n    if type(k)=='string' then return 's' .. k end\n    return k\nend\nlocal function index(i)\n    if type(i) ~= 'number' and numeric(i) then i = tonumber(R.numberKey(i)) end\n    assert(type(i)=='number' and i >= 0 and i % 1 == 0, 'expected nonnegative integer index')\n    return i\nend\n-- Keep index arithmetic separate: clx otherwise evaluates it for nonnumeric map keys.\nfunction R.offset(k) return index(k)+1 end\nfunction R.map(name, flat)\n    if type(name) ~= 'string' then return R.transform(name, flat) end\n    local m = {kind=name=='' and 'Map' or name, entries={}, order={}}\n    assert(#flat % 2 == 0, 'expected key/value pairs')\n    for i=1,#flat,2 do R.set(m, flat[i], flat[i+1]) end\n    return m\nend\nfunction R.get(o, k)\n    if type(o)=='string' then\n        local i = R.offset(k)\n        if i <= #o then return o:sub(i,i) end\n        return nil\n    end\n    if o.entries then\n        local e = o.entries[key(k)]\n        if e then return e.value end\n        return nil\n    end\n    if numeric(k) then return o[R.offset(k)] end\n    return o[k]\nend\nfunction R.set(o, k, v)\n    assert(v ~= nil, 'use None instead of nil')\n    if o.entries then\n        local id = key(k)\n        local e = o.entries[id]\n        if not e then\n            e = {key=k}\n            o.entries[id], o.order[#o.order+1] = e, e\n        end\n        e.value = v\n    else\n        local i = R.offset(k)\n        assert(o.kind=='List' and i <= #o, 'invalid list assignment')\n        o[i] = v\n    end\n    return v\nend\nfunction R.len(o) return type(o)=='table' and o.order and #o.order or #o end\nR.size = R.len\nfunction R.empty(o) return R.len(o)==0 end\nfunction R.is(o, kind, n)\n    return type(o)=='table' and o.kind==kind and (n==nil or R.len(o)==n)\nend\nlocal function equal(a,b,seen)\n    if rawequal(a,b) then return true end\n    if numeric(a) or numeric(b) then return numeric(a) and numeric(b) and key(a)==key(b) end\n    if type(a)~='table' or type(b)~='table' or not a.kind or a.kind~=b.kind then return false end\n    if a.tag~=b.tag or (not a.entries)~=(not b.entries) then return false end\n    if not (a.entries or a.tag or a.kind=='List' or a.kind=='Tuple') then return false end\n    if R.len(a)~=R.len(b) then return false end\n    if seen[a] and seen[a][b] then return true end\n    seen[a] = seen[a] or {}\n    seen[a][b] = true\n    if a.entries then\n        for id,e in pairs(a.entries) do\n            if not b.entries[id] or not equal(e.value,b.entries[id].value,seen) then return false end\n        end\n    else\n        for i=1,#a do if not equal(a[i],b[i],seen) then return false end end\n    end\n    return true\nend\nfunction R.eq(a,b) return equal(a,b,{}) end\nlocal function render(v,active)\n    if numeric(v) then return R.numberKey(v) end\n    if type(v)~='table' or not v.kind then return tostring(v) end\n    if active[v] then return '...' end\n    active[v] = true\n    local parts, left, right = {}, '(', ')'\n    if v.entries then\n        left, right = (v.kind=='Map' and '' or v.kind)..'{', '}'\n        for i,e in ipairs(v.order) do parts[i]=render(e.key,active)..': '..render(e.value,active) end\n    else\n        if v.tag then\n            left = v.kind..'('\n            if #v==0 then left,right=v.kind,'' end\n        elseif v.kind=='List' then left,right='[',']'\n        elseif v.kind=='Atom' then left,right='@'..v.name,''\n        elseif v.kind~='Tuple' then left,right='<'..v.kind..'>','' end\n        for i=1,#v do parts[i]=render(v[i],active) end\n    end\n    active[v]=nil\n    return left..table.concat(parts,', ')..right\nend\nfunction R.str(v) return render(v,{}) end\nfunction R.print(...)\n    local out = {}\n    for i=1,select('#',...) do out[i]=R.str(select(i,...)) end\n    print(table.concat(out,' '))\nend\n\nlocal tasks,current={},nil\nfunction R.generator(fn)\n    -- Capture a stable frame, not a parameter slot reused by clx on suspension.\n    local state={fn=fn}\n    local co = coroutine.create(function() state.fn(coroutine.yield) end)\n    return {kind='Generator', nextValue=function()\n        if coroutine.status(co)=='dead' then return nil end\n        while true do\n            local ok,v = coroutine.resume(co)\n            if not ok then error(v,0) end\n            if coroutine.status(co)=='dead' then return nil end\n            if not (current and current.wait) then return v end\n            -- Forward scheduler suspension through nested generator frames.\n            coroutine.yield()\n        end\n    end}\nend\nfunction R.iter(o)\n    if type(o)=='function' then return o end\n    if type(o)=='string' then return o:gmatch('.') end\n    if o.nextValue then return o.nextValue end\n    local i=0\n    return function()\n        i=i+1\n        if o.entries then\n            local e=o.order[i]\n            if e then return R.tuple(e.key,e.value) end\n            return nil\n        end\n        return o[i]\n    end\nend\nfunction R.enumerate(o,start)\n    return R.generator(function(emit)\n        local i=start or 0\n        for x in R.iter(o) do emit(R.tuple(i,x)); i=i+1 end\n    end)\nend\nfunction R.range(first,last,step)\n    if last==nil then first,last=0,first end\n    step=step or 1\n    assert(not R.eq(step,0),'zero range step')\n    return R.generator(function(emit)\n        local i, up=first,less(0,step)\n        while (up and less(i,last)) or (not up and less(last,i)) do\n            emit(i)\n            i=add(i,step)\n        end\n    end)\nend\nfunction R.collect(o)\n    local a=R.list()\n    for x in R.iter(o) do a[#a+1]=x end\n    return a\nend\nfunction R.transform(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then return R.Some(f(o[1])) end\n    if R.is(o,'Ok',1) then return R.Ok(f(o[1])) end\n    if R.is(o,'Err',1) then return o end\n    local a=R.list()\n    for x in R.iter(o) do R.push_back(a,f(x)) end\n    return a\nend\nfunction R.filter(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then if f(o[1]) then return o end return R.None end\n    local a=R.list()\n    for x in R.iter(o) do if f(x) then a[#a+1]=x end end\n    return a\nend\nfunction R.reduce(o,f,init)\n    local acc=init\n    for x in R.iter(o) do\n        if acc==nil then acc=x else acc=f(acc,x) end\n    end\n    return acc\nend\nfunction R.fold(o,init,f) return R.reduce(o,f,init) end\nfunction R.for_each(o,f) for x in R.iter(o) do f(x) end end\nR.foreach=R.for_each\nfunction R.any(o,f) for x in R.iter(o) do if f(x) then return true end end return false end\nfunction R.all(o,f) for x in R.iter(o) do if not f(x) then return false end end return true end\nfunction R.sum(o) return R.reduce(o,add,0) end\nfunction R.zip(a,b)\n    if a==R.None or R.is(a,'Some',1) or b==R.None or R.is(b,'Some',1) then\n        if R.is(a,'Some',1) and R.is(b,'Some',1) then return R.Some(R.tuple(a[1],b[1])) end\n        return R.None\n    end\n    local nextB=R.iter(b)\n    local out=R.list()\n    for x in R.iter(a) do\n        local y=nextB()\n        if y==nil then break end\n        out[#out+1]=R.tuple(x,y)\n    end\n    return out\nend\nfunction R.keys(m) return R.transform(m,function(p) return p[1] end) end\nfunction R.values(m) return R.transform(m,function(p) return p[2] end) end\n\n-- Vector capacity is a logical high-water mark; Lua manages physical storage.\nlocal function bound(a,i)\n    i=index(i)\n    assert(i<=#a,'index out of bounds')\n    return i\nend\nfunction R.at(a,i)\n    local v=R.get(a,i)\n    assert(v~=nil,'index out of bounds')\n    return v\nend\nfunction R.front(a) return R.at(a,0) end\nfunction R.back(a) return R.at(a,#a-1) end\nfunction R.capacity(a) return math.max(#a,a.cap or 0) end\nfunction R.reserve(a,n) a.cap=math.max(R.capacity(a),index(n)); return a end\nfunction R.shrink_to_fit(a) a.cap=#a; return a end\nfunction R.insert(a,i,v)\n    assert(v~=nil,'cannot insert nil')\n    table.insert(a,bound(a,i)+1,v)\n    return a\nend\nfunction R.push_back(a,v) return R.insert(a,#a,v) end\nfunction R.push_front(a,v) return R.insert(a,0,v) end\nR.push,R.append,R.emplace_back=R.push_back,R.push_back,R.push_back\nfunction R.remove(a,i)\n    R.reserve(a,#a)\n    R.at(a,i)\n    return table.remove(a,index(i)+1)\nend\nfunction R.pop_back(a) return R.remove(a,#a-1) end\nfunction R.pop_front(a) return R.remove(a,0) end\nR.pop=R.pop_back\nfunction R.erase(a,i,j)\n    if a.entries then\n        local id=key(i)\n        for p,e in ipairs(a.order) do\n            if e==a.entries[id] then table.remove(a.order,p); a.entries[id]=nil; break end\n        end\n        return a\n    end\n    i=bound(a,i)\n    j=bound(a,j or i+1)\n    assert(j>=i,'reversed erase range')\n    R.reserve(a,#a)\n    for p=i+1,#a do a[p]=a[p+j-i] end\n    return a\nend\nfunction R.clear(a)\n    if a.entries then a.entries,a.order={},{}; return a end\n    return R.erase(a,0,#a)\nend\nfunction R.resize(a,n,v)\n    n=index(n)\n    if n<#a then return R.erase(a,n,#a) end\n    if v==nil then v=R.None end\n    for i=#a+1,n do a[i]=v end\n    return a\nend\nfunction R.extend(a,b)\n    if a==b then b=R.collect(b) end\n    for x in R.iter(b) do a[#a+1]=x end\n    return a\nend\nfunction R.assign(a,b,v)\n    if a==b then return a end\n    R.clear(a)\n    if numeric(b) then return R.resize(a,b,v) end\n    return R.extend(a,b)\nend\nfunction R.slice(a,i,j)\n    if type(a)=='string' then\n        local n=#a\n        i=index(i or 0); j=index(j or n)\n        assert(j<=n,'string slice out of bounds')\n        assert(j>=i,'reversed string slice range')\n        return a:sub(i+1,j)\n    end\n    local out=R.list()\n    for p=bound(a,i or 0)+1,bound(a,j or #a) do out[#out+1]=a[p] end\n    return out\nend\nfunction R.swap(a,i,j)\n    if j==nil then\n        local tmp=R.collect(a)\n        R.assign(a,i); R.assign(i,tmp)\n    else\n        local x,y=R.at(a,i),R.at(a,j)\n        R.set(a,i,y); R.set(a,j,x)\n    end\n    return a\nend\nfunction R.reverse(a)\n    for i=1,math.floor(#a/2) do local j=#a-i+1; a[i],a[j]=a[j],a[i] end\n    return a\nend\nfunction R.sort(a,f)\n    if f then table.sort(a,function(x,y) return f(x,y) end) else table.sort(a,less) end\n    return a\nend\nfunction R.sorted(o,f) return R.sort(R.collect(o),f) end\nfunction R.find_if(o,f)\n    local i=0\n    for x in R.iter(o) do if f(x) then return i end; i=i+1 end\n    return -1\nend\nfunction R.find(o,v) return R.find_if(o,function(x) return R.eq(x,v) end) end\nfunction R.contains(o,v)\n    if type(o)=='string' then return type(v)=='string' and o:find(v,1,true)~=nil end\n    if type(o)=='table' and o.entries then return o.entries[key(v)]~=nil end\n    return R.find(o,v)~=-1\nend\nfunction R.count(o,v)\n    local n=0\n    for x in R.iter(o) do if R.eq(x,v) then n=n+1 end end\n    return n\nend\n\n-- FIFO queues with constant-time removal of losing select cases.\nlocal function push(q,node)\n    node.prev,node.owner=q.last,q\n    if q.last then q.last.next=node else q.first=node end\n    q.last=node\nend\nlocal function unlink(node)\n    local q=node.owner\n    if node.prev then node.prev.next=node.next else q.first=node.next end\n    if node.next then node.next.prev=node.prev else q.last=node.prev end\n    node.prev,node.next,node.owner=nil,nil,nil\nend\nlocal function cancel(w)\n    for _,node in ipairs(w) do unlink(node) end\nend\nlocal function register(w,q,i,v)\n    local node={waiter=w,i=i,value=v}\n    w[#w+1]=node\n    push(q,node)\nend\nlocal function wake(node,value,err)\n    local w=node.waiter\n    cancel(w)\n    w.i,w.value,w.err=node.i,value,err\n    if w.task then push(tasks,w.task) end\nend\nlocal function tick()\n    local t=tasks.first\n    unlink(t)\n    current=t\n    local result=pack(coroutine.resume(t.co))\n    current=nil\n    if coroutine.status(t.co)=='dead' then\n        t.result=result\n        while t.joiners.first do wake(t.joiners.first) end\n    elseif not t.wait then push(tasks,t) end\nend\nlocal function park(w)\n    if current then\n        -- Generator frames forward this suspension to the task coroutine.\n        current.wait=w\n        coroutine.yield()\n        current.wait=nil\n    else\n        while not w.i do\n            if not tasks.first then\n                cancel(w)\n                error('cooperative scheduler deadlock')\n            end\n            tick()\n        end\n    end\n    if w.err then error(w.err,0) end\n    return w.i,w.value\nend\nfunction R.spawn(fn,...)\n    local args=pack(...)\n    args.fn=fn\n    local t={kind='Task',joiners={},co=coroutine.create(function() return args.fn(unpack(args,1,args.n)) end)}\n    push(tasks,t)\n    return t\nend\nfunction R.join(t)\n    if not t.result then\n        local w={task=current}\n        register(w,t.joiners,1)\n        park(w)\n    end\n    local r=t.result\n    if not r[1] then error(r[2],0) end\n    return unpack(r,2,r.n)\nend\nfunction R.yield(...)\n    local co,main=coroutine.running()\n    if co and not main then return coroutine.yield(...) end\n    if tasks.first then tick() end\nend\nfunction R.channel(cap)\n    return {kind='Channel',limit=cap and index(cap) or math.huge,head=1,tail=0,queue={},send={},recv={}}\nend\nfunction R.chan(n) return R.channel(n or 0) end\nlocal function buffer(c,v)\n    c.tail=c.tail+1\n    c.queue[c.tail]=v\nend\nlocal function trySend(c,v)\n    assert(not c.closed,'closed channel')\n    if c.recv.first then wake(c.recv.first,v)\n    elseif c.tail-c.head+1<c.limit then buffer(c,v)\n    else return false end\n    return true\nend\nlocal function tryRecv(c)\n    local sender=c.send.first\n    if c.head<=c.tail then\n        local v=c.queue[c.head]\n        c.queue[c.head],c.head=nil,c.head+1\n        -- Reserve the freed slot before another sender can overtake this one.\n        if sender then buffer(c,sender.value); wake(sender) end\n        return true,v\n    end\n    if sender then wake(sender); return true,sender.value end\n    return c.closed,nil\nend\nfunction R.send(c,v)\n    assert(v~=nil,'cannot send nil')\n    if not trySend(c,v) then\n        local w={task=current}\n        register(w,c.send,1,v)\n        park(w)\n    end\nend\nfunction R.recv(c)\n    local ok,v=tryRecv(c)\n    if ok then return v end\n    local w={task=current}\n    register(w,c.recv,1)\n    local _,value=park(w)\n    return value\nend\nR.receive=R.recv\nfunction R.select(cases,hasDefault)\n    for _,case in ipairs(cases) do\n        assert(case[1]=='recv' or case[1]=='send','invalid select operation')\n        assert(case[2].kind=='Channel','expected channel')\n        assert(case[1]~='send' or case[3]~=nil,'cannot send nil')\n    end\n    -- Probe before registering so a select cannot rendezvous with itself.\n    for i,case in ipairs(cases) do\n        if case[1]=='recv' then\n            local ok,v=tryRecv(case[2])\n            if ok then return i,v end\n        elseif trySend(case[2],case[3]) then return i,nil end\n    end\n    if hasDefault then return 0,nil end\n    local w={task=current}\n    for i,case in ipairs(cases) do register(w,case[2][case[1]],i,case[3]) end\n    return park(w)\nend\nfunction R.close(c)\n    c.closed=true\n    while c.recv.first do wake(c.recv.first) end\n    while c.send.first do wake(c.send.first,nil,'closed channel') end\nend\n\nlocal ffi\nlocal function native()\n    if not ffi then\n        local ok,mod=pcall(require,'ffi')\n        assert(ok,'C interop requires LuaJIT ffi')\n        ffi=mod\n    end\n    return ffi\nend\nfunction R.cdef(decl) return native().cdef(decl) end\nfunction R.loadlib(name) return native().load(name) end\nfunction R.cstr(ptr) return native().string(ptr) end\n-- FFI returns 64-bit integers as cdata. Convert them to Simp numbers.\nfunction R.cvalue(v)\n    if type(v)~='cdata' then return v end\n    local s=tostring(v)\n    local digits=s:match('^(-?%d+)LL$') or s:match('^(-?%d+)ULL$')\n    if digits then return R.num(digits) end\n    return v\nend\n-- C takes machine numbers: convert arbitrary-precision values at the boundary.\nlocal function cplain(v)\n    if type(v)=='table' and R.numeric(v) then return tonumber(R.numberKey(v)) end\n    return v\nend\nfunction R.cargs(...)\n    local n=select('#',...)\n    local a={}\n    for i=1,n do a[i]=cplain((select(i,...))) end\n    return unpack(a,1,n)\nend\nlocal common_cdefs_ready=false\nlocal function ensure_common_cdefs()\n    if common_cdefs_ready then return end\n    native().cdef[[\nint abs(int);\nlong labs(long);\ndouble fabs(double);\ndouble sqrt(double);\ndouble pow(double, double);\ndouble floor(double);\ndouble ceil(double);\ndouble exp(double);\ndouble log(double);\ndouble sin(double);\ndouble cos(double);\ndouble tan(double);\nsize_t strlen(const char *);\nint strcmp(const char *, const char *);\nint toupper(int);\nint tolower(int);\n]]\n    common_cdefs_ready=true\nend\nR.C=setmetatable({}, {\n    __index=function(_,name) return function(...) ensure_common_cdefs(); return R.cvalue(native().C[name](R.cargs(...))) end end,\n    __call=function(_,name,...) ensure_common_cdefs(); return R.cvalue(native().C[name](R.cargs(...))) end\n})\nend\n\n-- Embedded after local R = {}. Magnitudes are unsigned decimal strings;\n-- scale counts fractional places. Keep native results short enough that\n-- LuaJIT's default tostring never rounds them or switches to exponent form.\ndo\n    local mt = {}\n    local function trim(s)\n        local i = s:find('[^0]')\n        return i and s:sub(i) or '0'\n    end\n\n    local function pad(s, n)\n        if s == '0' or n == 0 then return s end\n        return s .. string.rep('0', n)\n    end\n\n    local function make(sign, digits, scale)\n        digits = trim(digits)\n        if digits == '0' then return 0 end\n        if scale < 0 then\n            digits, scale = pad(digits, -scale), 0\n        elseif scale > 0 then\n            local last = #digits\n            while scale > 0 and digits:byte(last) == 48 do\n                last, scale = last - 1, scale - 1\n            end\n            digits = digits:sub(1, last)\n        end\n        if scale == 0 and #digits <= 14 then return sign * tonumber(digits) end\n        return setmetatable({sign = sign, digits = digits, scale = scale}, mt)\n    end\n\n    function R.num(s)\n        if type(s) ~= 'string' then error('expected numeric string') end\n        local body, exp = s:match('^([+-]?[%d.]+)[eE]([+-]?%d+)$')\n        local prefix, whole, frac = (body or s):match('^([+-]?)(%d*)%.?(%d*)$')\n        if not prefix or whole .. frac == '' then error('invalid number: ' .. s) end\n        exp = tonumber(exp or '0')\n        if exp < -1000000 or exp > 1000000 then error('decimal exponent out of range') end\n        return make(prefix == '-' and -1 or 1, whole .. frac, #frac - exp)\n    end\n\n    function R.numeric(v)\n        if type(v) == 'number' then return v > -math.huge and v < math.huge end\n        return type(v) == 'table' and getmetatable(v) == mt\n    end\n\n    local function parts(v)\n        if not R.numeric(v) then error('expected finite number') end\n        if type(v) == 'table' then return v.sign, v.digits, v.scale end\n        if v == 0 then return 1, '0', 0 end\n        if v % 1 ~= 0 then return parts(R.num(tostring(v))) end\n        local s = math.type and math.type(v) == 'integer' and tostring(v) or string.format('%.0f', v)\n        if v < 0 then return -1, s:sub(2), 0 end\n        return 1, s, 0\n    end\n\n    function R.numberKey(v)\n        local sign, d, k = parts(v)\n        if k >= #d then\n            d = '0.' .. string.rep('0', k - #d) .. d\n        elseif k > 0 then\n            d = d:sub(1, #d-k) .. '.' .. d:sub(#d-k+1)\n        end\n        return (sign < 0 and '-' or '') .. d\n    end\n\n    local function cmp(a, b)\n        if #a ~= #b then return #a < #b and -1 or 1 end\n        if a == b then return 0 end\n        return a < b and -1 or 1\n    end\n\n    local function align(a, i, b, j)\n        local k = math.max(i, j)\n        return pad(a, k-i), pad(b, k-j), k\n    end\n\n    function R.compare(x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if s ~= t then return s end\n        return s * cmp(align(a, i, b, j))\n    end\n\n    function R.neg(x)\n        local s, a, i = parts(x)\n        return make(-s, a, i)\n    end\n\n    -- Compute a + direction*b, with a >= b for subtraction.\n    local function combine(a, b, direction)\n        local out, carry = {}, 0\n        local n = math.max(#a, #b)\n        for p = 0, n-1 do\n            local x = p < #a and a:byte(#a-p)-48 or 0\n            local y = p < #b and b:byte(#b-p)-48 or 0\n            local z = x + direction*y + carry\n            out[n-p+1] = string.char(48 + z%10)\n            carry = math.floor(z/10)\n        end\n        out[1] = carry == 1 and '1' or ''\n        return trim(table.concat(out))\n    end\n\n    -- Base 10^6 keeps each multiply-accumulate below 2^53 on LuaJIT.\n    local function chunks(d)\n        local v = {}\n        for i = #d, 1, -6 do v[#v+1] = tonumber(d:sub(math.max(1, i-5), i)) end\n        return v\n    end\n\n    local function mul(a, b)\n        if a == '0' or b == '0' then return '0' end\n        local x, y, out = chunks(a), chunks(b), {}\n        for i = 1, #x do\n            local carry = 0\n            for j = 1, #y do\n                local p = i+j-1\n                local z = x[i]*y[j] + (out[p] or 0) + carry\n                out[p], carry = z%1000000, math.floor(z/1000000)\n            end\n            out[i+#y] = carry\n        end\n        local text = {}\n        for i = #out, 1, -1 do text[#text+1] = string.format('%06d', out[i]) end\n        return trim(table.concat(text))\n    end\n\n    local function divide(a, b, fractional)\n        if b == '0' then error('division by zero') end\n        local multiples = {[0] = '0', b}\n        for n = 2, 9 do multiples[n] = combine(multiples[n-1], b, 1) end\n        local rem, out = '0', {}\n        local function step(d)\n            rem = trim(rem .. d)\n            local n = 9\n            while cmp(rem, multiples[n]) < 0 do n = n-1 end\n            if n > 0 then rem = combine(rem, multiples[n], -1) end\n            out[#out+1] = string.char(48+n)\n        end\n        for p = 1, #a do step(a:sub(p,p)) end\n        local q = trim(table.concat(out))\n        if not fractional or rem == '0' then return q, rem, 0 end\n\n        -- A terminating reduced denominator divides 10^k for k <= log2(b).\n        -- Continue far enough to distinguish it from a repeating quotient.\n        local limit = math.max(4*#b, #b+34)\n        out = {}\n        while rem ~= '0' and #out < limit do step('0') end\n        local frac = table.concat(out)\n        if rem ~= '0' then\n            if #q > 34 then return pad(q:sub(1,34), #q-34), rem, 0 end\n            local places = q == '0' and frac:find('[^0]')+33 or 34-#q\n            frac = frac:sub(1, places)\n        end\n        return q .. frac, rem, #frac\n    end\n\n    local function power(x, sign, exponent, scale)\n        if scale ~= 0 then error('expected integer exponent') end\n        if exponent == '0' then return 1 end\n        if R.compare(x, 0) == 0 then\n            if sign < 0 then error('division by zero') end\n            return 0\n        end\n        if R.compare(x, 1) == 0 then return 1 end\n        if R.compare(x, -1) == 0 then return exponent:byte(-1)%2 == 0 and 1 or -1 end\n        local n = tonumber(exponent)\n        if n > 9007199254740991 then error('power exponent out of range') end\n        local result = 1\n        while n > 0 do\n            if n%2 == 1 then result = R.arith('*', result, x) end\n            n = math.floor(n/2)\n            if n > 0 then x = R.arith('*', x, x) end\n        end\n        if sign < 0 then return R.arith('/', 1, result) end\n        return result\n    end\n\n    function R.arith(op, x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if op == '*' then return make(s*t, mul(a,b), i+j) end\n        if op == '^' or op == '**' then return power(x, t, b, j) end\n        local k\n        a, b, k = align(a, i, b, j)\n        if op == '+' or op == '-' then\n            if op == '-' then t = -t end\n            if s == t then return make(s, combine(a,b,1), k) end\n            if cmp(a,b) < 0 then return make(t, combine(b,a,-1), k) end\n            return make(s, combine(a,b,-1), k)\n        end\n        if op == '/' or op == '//' or op == '%' then\n            local q, r, places = divide(a, b, op == '/')\n            if op == '/' then return make(s*t, q, places) end\n            if s ~= t and r ~= '0' then\n                q, r = combine(q,'1',1), combine(b,r,-1)\n            end\n            if op == '%' then return make(t, r, k) end\n            return make(s*t, q, 0)\n        end\n        error('unknown arithmetic operator: ' .. tostring(op))\n    end\n\n    function R.abs(x)\n        if R.compare(x,0) < 0 then return R.neg(x) end\n        return x\n    end\n    function R.min(x,y)\n        if R.compare(x,y) <= 0 then return x end\n        return y\n    end\n    function R.max(x,y)\n        if R.compare(x,y) >= 0 then return x end\n        return y\n    end\n    function R.clamp(x,lo,hi)\n        assert(R.compare(lo,hi) <= 0,'clamp bounds reversed')\n        if R.compare(x,lo) < 0 then return lo end\n        if R.compare(x,hi) > 0 then return hi end\n        return x\n    end\n    function R.floor(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s < 0 and -1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s < 0 and frac:find('[^0]') then return R.arith('-',v,1) end\n        return v\n    end\n    function R.ceil(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s > 0 and 1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s > 0 and frac:find('[^0]') then return R.arith('+',v,1) end\n        return v\n    end\n    function R.round(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        local whole = #a > k and a:sub(1,#a-k) or '0'\n        local frac = #a > k and a:sub(#a-k+1) or string.rep('0',k-#a)..a\n        local v = make(1,whole,0)\n        if frac:byte(1) >= 53 then v = R.arith('+',v,1) end\n        if s < 0 then return R.neg(v) end\n        return v\n    end\n    function R.gcd(a,b)\n        local _,_,ka = parts(a); local _,_,kb = parts(b)\n        assert(ka == 0 and kb == 0,'gcd expects integers')\n        local x,y = R.abs(a),R.abs(b)\n        while R.compare(y,0) ~= 0 do\n            local r = R.arith('%',x,y)\n            x,y = y,R.abs(r)\n        end\n        return x\n    end\n    function R.divmod(a,b)\n        return R.tuple(R.arith('//',a,b), R.arith('%',a,b))\n    end\n    function R.sqrt(x)\n        if R.compare(x,0) < 0 then error('sqrt of negative number') end\n        if R.compare(x,0) == 0 then return 0 end\n        local approx = tonumber(R.numberKey(x))\n        if not approx or approx == math.huge then error('number out of range for sqrt') end\n        local y = R.num(string.format('%.17g',math.sqrt(approx)))\n        for _=1,8 do y = R.arith('/',R.arith('+',y,R.arith('/',x,y)),2) end\n        return y\n    end\n    function R.pow(x,y) return R.arith('^',x,y) end\n    function R.parse_int(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?%d+$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.parse_decimal(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?[%d%.]+[eE]?[+-]?%d*$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.random() return math.random() end\n    function R.random_int(lo,hi)\n        local a,b = tonumber(R.numberKey(lo)),tonumber(R.numberKey(hi))\n        assert(a and b and a <= b,'invalid random range')\n        return math.random(a,b)\n    end\n    function R.random_seed(seed)\n        math.randomseed(tonumber(R.numberKey(seed)))\n        return R.None\n    end\n\n    mt.__tostring, mt.__unm = R.numberKey, R.neg\n    mt.__eq = function(a,b) return R.compare(a,b) == 0 end\n    mt.__lt = function(a,b) return R.compare(a,b) < 0 end\n    mt.__le = function(a,b) return R.compare(a,b) <= 0 end\n    for name, op in pairs({__add='+', __sub='-', __mul='*', __div='/', __idiv='//', __mod='%', __pow='^'}) do\n        mt[name] = function(a,b) return R.arith(op,a,b) end\n    end\nend\n\ndo\nlocal unpack = table.unpack or unpack\nlocal spread, kw, named = {}, {}, {}\nfunction R.spread(list) return setmetatable({list}, spread) end\nfunction R.kw(map) return setmetatable({map}, kw) end\nfunction R.named(name,value) return setmetatable({name,value}, named) end\n\nfunction R.args(...)\n    local a,k = R.list(), R.map('',{})\n    local function keyword(name,value)\n        assert(type(name)=='string', 'expected string keyword')\n        assert(R.get(k,name)==nil, 'duplicate keyword: '..name)\n        R.set(k,name,value)\n    end\n    for i=1,select('#',...) do\n        local v = select(i,...)\n        local marker = getmetatable(v)\n        if marker==spread then\n            assert(R.is(v[1],'List') or R.is(v[1],'Tuple'), 'expected list to spread')\n            for _,x in ipairs(v[1]) do a[#a+1]=x end\n        elseif marker==kw then\n            assert(type(v[1])=='table' and v[1].entries, 'expected keyword map')\n            for _,e in ipairs(v[1].order) do keyword(e.key,e.value) end\n        elseif marker==named then\n            keyword(v[1],v[2])\n        else\n            assert(v~=nil, 'use None instead of nil')\n            a[#a+1]=v\n        end\n    end\n    return a,k\nend\n\n-- Keep keywords marked so forwarding through a vararg wrapper is lossless.\nfunction R.call(fn,...)\n    for i=1,select('#',...) do\n        local marker = getmetatable((select(i,...)))\n        if marker==spread or marker==kw or marker==named then\n            local a,k = R.args(...)\n            if #k.order>0 then a[#a+1]=R.kw(k) end\n            return fn(unpack(a))\n        end\n    end\n    return fn(...)\nend\n\nlocal callable = {__call=function(self,...) return R.call(self.fn,...) end}\nlocal nameKey,docKey,wrappedKey = R.atom('name'),R.atom('doc'),R.atom('wrapped')\nfunction R.fn(name,fn,doc)\n    return setmetatable({kind='Fn',fn=R.catch(fn),[nameKey]=name,[docKey]=doc or R.None,[wrappedKey]=R.None}, callable)\nend\nR.FunTools = {__module=true}\nfunction R.FunTools.wraps(original)\n    return function(wrapper)\n        if type(wrapper)=='function' then wrapper=R.fn(original[nameKey],wrapper) end\n        wrapper[nameKey],wrapper[docKey],wrapper[wrappedKey] = original[nameKey],original[docKey],original\n        return wrapper\n    end\nend\nfunction R.field(v,name)\n    if v.__module then\n        assert(v[name]~=nil,'unknown field: '..name)\n        return v[name]\n    end\n    return R.get(v,R.atom(name))\nend\nfunction R.dot(receiver,name,fallback,...)\n    if receiver==R.C then return R.call(R.C[name],...) end\n    if type(receiver)=='table' and receiver.__module then\n        assert(name:sub(1,1)~='_', 'private module field: '..name)\n        local field = R.get(receiver,name)\n        assert(field~=nil, 'unknown module field: '..name)\n        return R.call(field,...)\n    end\n    if type(receiver)=='table' and (receiver.entries or receiver.kind=='Fn') then\n        local field=R.get(receiver,R.atom(name))\n        if field~=nil then return R.call(field,...) end\n    end\n    return R.call(fallback,receiver,...)\nend\n\nlocal function kind(v)\n    if R.numeric(v) then return 'Num' end\n    local t = type(v)\n    if t=='table' then return rawget(v,'kind') or t end\n    if t=='string' then return 'Str' end\n    if t=='boolean' then return 'Bool' end\n    if t=='function' then return 'Fn' end\n    return t\nend\n\n-- Split only outside nested generic arguments.\nlocal function split(s,sep)\n    local parts,start,depth = {},1,0\n    for i=1,#s do\n        local c=s:sub(i,i)\n        if c=='[' or c=='<' or c=='{' then depth=depth+1\n        elseif c==']' or c=='>' or c=='}' then depth=depth-1\n        elseif depth==0 and c==sep then\n            parts[#parts+1]=s:sub(start,i-1)\n            start=i+1\n        end\n    end\n    parts[#parts+1]=s:sub(start)\n    return parts\nend\nlocal function isChar(v)\n    return type(v)=='string' and v:match('^[%z\\1-\\127\\194-\\244][\\128-\\191]*$')~=nil\nend\nlocal function dynamicType(v)\n    local t=kind(v)\n    if t=='Num' then return R.numberKey(v):find('%.') and 'Decimal' or 'Int' end\n    if t=='Str' and isChar(v) then return 'Char' end\n    return t\nend\nlocal function matches(v,s,G)\n    local union=split(s,'|')\n    if #union>1 then\n        -- Only commit bindings from a successful alternative.\n        for _,alt in ipairs(union) do\n            local trial=setmetatable({}, {__index=G})\n            if matches(v,alt,trial) then\n                for name,t in pairs(trial) do G[name]=t end\n                return true\n            end\n        end\n        return false\n    end\n    local record,keys=s:match('^([%w_]+)%%{(.*)}$')\n    if record then\n        if kind(v)~=record or type(v)~='table' or not v.entries then return false end\n        local required,extras={},{}\n        for k in keys:gmatch('[^,]+') do\n            local prefix=k:sub(1,1)\n            if prefix==\"'\" then extras[#extras+1]=k\n            else\n                local key\n                if prefix=='@' then key=R.atom(k:sub(2))\n                else key=k:sub(2):gsub('..',function(pair) return string.char(tonumber(pair,16)) end) end\n                if R.get(v,key)==nil then return false end\n                required[key]=true\n            end\n        end\n        if #extras==0 then return true end\n        local function accepts(extra,t)\n            local g=G[extra]\n            if g==nil then return true end\n            if type(g)=='string' then return g==t end\n            if type(g)=='table' then return g[t]==true end\n            return false\n        end\n        local function repr(key)\n            if type(key)=='string' then return 's'..key end\n            if R.numeric(key) then return 'n'..R.numberKey(key) end\n            if type(key)=='table' and key.kind=='Atom' then return 'a'..key.name end\n            return type(key)..R.str(key)\n        end\n        local available={}\n        for _,e in ipairs(v.order) do\n            if not required[e.key] then\n                available[#available+1]={key=e.key,type=dynamicType(e.key)}\n            end\n        end\n        table.sort(available,function(a,b)\n            if a.type~=b.type then return a.type<b.type end\n            return repr(a.key)<repr(b.key)\n        end)\n        local assignment,used,results={},{},{}\n        local found=false\n        local function search(pos)\n            if pos>#extras then\n                found=true\n                for i,extra in ipairs(extras) do\n                    local set=results[extra]\n                    if not set then set={}; results[extra]=set end\n                    set[assignment[i]]=true\n                end\n                return\n            end\n            local extra=extras[pos]\n            for idx,cand in ipairs(available) do\n                if not used[idx] and accepts(extra,cand.type) then\n                    used[idx]=true\n                    assignment[pos]=cand.type\n                    search(pos+1)\n                    used[idx]=false\n                    assignment[pos]=nil\n                end\n            end\n        end\n        search(1)\n        if not found then return false end\n        for extra,set in pairs(results) do G[extra]=set end\n        return true\n    end\n    local base,args=s:match('^([%w_]+)%[(.*)%]$')\n    if not base then base,args=s:match('^([%w_]+)<(.*)>$') end\n    if not base then base,args=s:match(\"^([%w_]+)('[%w_]+)$\") end\n    base=base or s\n    if base=='Any' then return true end\n    if base:sub(1,1)==\"'\" then\n        local t=dynamicType(v)\n        if type(G[base])=='table' then\n            if not G[base][t] then return false end\n            G[base]=t\n            return true\n        end\n        if G[base] then return G[base]==t end\n        G[base]=t\n        return true\n    end\n    if base=='Option' then return v==R.None or (R.is(v,'Some',1) and (not args or matches(v[1],args,G))) end\n    if base=='Result' then return R.is(v,'Ok',1) or R.is(v,'Err',1) end\n    if base=='Decimal' then return R.numeric(v) end\n    if base=='Char' then return isChar(v) end\n    if base=='Number' then return R.numeric(v) end\n    if base=='Int' then return R.numeric(v) and not R.numberKey(v):find('%.') end\n    if kind(v)~=base then return false end\n    if not args then return true end\n    local types=split(args,',')\n    if base=='List' then\n        if #types~=1 then return false end\n        for _,x in ipairs(v) do if not matches(x,types[1],G) then return false end end\n    elseif base=='Map' then\n        if #types~=2 then return false end\n        for _,e in ipairs(v.order) do\n            if not matches(e.key,types[1],G) or not matches(e.value,types[2],G) then return false end\n        end\n    elseif base=='Tuple' then\n        if #types~=#v then return false end\n        for i,t in ipairs(types) do if not matches(v[i],t,G) then return false end end\n    end\n    return true\nend\nfunction R.typed(value,s,G,label)\n    assert(matches(value,(s:gsub('%s+','')),G or {}), 'expected '..(label or s)..', got '..kind(value))\n    return value\nend\nR.listAssign = R.assign\nfunction R.assign(old,new)\n    assert(kind(old)==kind(new), 'cannot assign '..kind(new)..' to '..kind(old))\n    return new\nend\n\nR.ops = {}\nlocal active = setmetatable({}, {__mode='k'})\nfunction R.bin(op,a,b)\n    local fn=R.ops[op]\n    if fn then\n        -- Re-entering the same operator from its overload uses the built-in.\n        local thread=coroutine.running() or R\n        local busy=active[thread] or {}\n        if not busy[op] then\n            active[thread],busy[op]=busy,true\n            local ok,result=pcall(R.call,fn,a,b)\n            busy[op]=nil\n            if not ok then error(result,0) end\n            return result\n        end\n    end\n    if op=='in' then return R.contains(b,a) end\n        if op=='is' then return rawequal(a,b) end\n        if op=='==' then return R.eq(a,b) end\n    if op=='!=' or op=='~=' then return not R.eq(a,b) end\n    local cmp\n    if R.numeric(a) and R.numeric(b) then\n        if op~='<' and op~='>' and op~='<=' and op~='>=' then return R.arith(op,a,b) end\n        cmp=R.compare(a,b)\n    elseif type(a)=='string' and type(b)=='string' then\n        if op=='+' or op=='..' then return a..b end\n        if op=='/' then\n            if a=='' then return b end\n            return (a:gsub('/+$',''))..'/'..(b:gsub('^/+',''))\n        end\n        cmp=a==b and 0 or (a<b and -1 or 1)\n    end\n    if cmp then\n        if op=='<' then return cmp<0 end\n        if op=='>' then return cmp>0 end\n        if op=='<=' then return cmp<=0 end\n        if op=='>=' then return cmp>=0 end\n    end\n    error('unsupported operator: '..kind(a)..' '..op..' '..kind(b))\nend\n\n-- ",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"?"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," raises an unwind marker that R.catch turns into an early return from\n-- the innermost R.fn call. This keeps ? usable inside short-circuit\n-- expressions, arguments, closures and if-expressions.\nlocal unwind = {}\nfunction R.propagate(v)\n    if R.is(v,'Err') or v==R.None then\n        error({[unwind]=true,value=v},0)\n    end\n    assert(R.is(v,'Ok',1) or R.is(v,'Some',1),'expected Result or Option')\n    return v[1]\nend\nfunction R.catch(fn)\n    return function(...)\n        local ok,value=pcall(fn,...)\n        if ok then return value end\n        if type(value)=='table' and value[unwind] then return value.value end\n        error(value,0)\n    end\nend\nend\n\n-- Higher-level pure Lua standard library used by the implicit Prelude.\ndo\nlocal task_join = R.join\nlocal function kind(v) return type(v)=='table' and v.kind or nil end\nlocal function is_some(v) return R.is(v,'Some',1) end\nlocal function is_ok(v) return R.is(v,'Ok',1) end\nlocal function is_err(v) return R.is(v,'Err',1) end\nlocal function present(v) return is_some(v) or is_ok(v) end\nlocal function message(v)\n    if type(v)=='string' then return v end\n    return R.str(v)\nend\nlocal function order(a,b)\n    if R.numeric(a) and R.numeric(b) then return R.compare(a,b) end\n    if a < b then return -1 end\n    if a > b then return 1 end\n    return 0\nend\nlocal function utf8chars(s)\n    local out = {}\n    local i,n = 1,#s\n    while i <= n do\n        local b = s:byte(i)\n        local width = 1\n        if b >= 240 then width = 4 elseif b >= 224 then width = 3 elseif b >= 192 then width = 2 end\n        if i + width - 1 > n then width = 1 end\n        out[#out+1] = s:sub(i,i+width-1)\n        i = i + width\n    end\n    return out\nend\n\n-- ---- strings ----\nfunction R.split(text, separator)\n    assert(type(text)=='string' and type(separator)=='string','split expects strings')\n    local out = R.list()\n    if separator == '' then\n        out = utf8chars(text)\n        return out\n    end\n    local pos = 1\n    while true do\n        local first,last = text:find(separator,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        pos = last + 1\n    end\n    return out\nend\nfunction R.join(items, separator)\n    if separator == nil then return task_join(items) end\n    assert(type(separator)=='string','join separator must be a string')\n    local parts = {}\n    local i = 0\n    for value in R.iter(items) do\n        i = i + 1\n        parts[i] = type(value)=='string' and value or R.str(value)\n    end\n    return table.concat(parts,separator)\nend\nfunction R.lower(text)\n    assert(type(text)=='string','lower expects a string')\n    return string.lower(text)\nend\nfunction R.upper(text)\n    assert(type(text)=='string','upper expects a string')\n    return string.upper(text)\nend\nfunction R.trim(text)\n    assert(type(text)=='string','trim expects a string')\n    return (text:gsub('^%s+',''):gsub('%s+$',''))\nend\nfunction R.trim_start(text)\n    assert(type(text)=='string','trim_start expects a string')\n    return (text:gsub('^%s+',''))\nend\nfunction R.trim_end(text)\n    assert(type(text)=='string','trim_end expects a string')\n    return (text:gsub('%s+$',''))\nend\nfunction R.starts_with(text,prefix)\n    assert(type(text)=='string' and type(prefix)=='string','starts_with expects strings')\n    return text:sub(1,#prefix) == prefix\nend\nfunction R.ends_with(text,suffix)\n    assert(type(text)=='string' and type(suffix)=='string','ends_with expects strings')\n    return suffix == '' or text:sub(#text-#suffix+1) == suffix\nend\nfunction R.replace(text,old,new)\n    assert(type(text)=='string' and type(old)=='string' and type(new)=='string','replace expects strings')\n    if old == '' then return text end\n    local out,pos = {},1\n    while true do\n        local first,last = text:find(old,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        out[#out+1] = new\n        pos = last + 1\n    end\n    return table.concat(out)\nend\nfunction R.utf8_len(text)\n    assert(type(text)=='string','utf8_len expects a string')\n    return #utf8chars(text)\nend\nfunction R.utf8_chars(text)\n    assert(type(text)=='string','utf8_chars expects a string')\n    local out = R.list()\n    for _,ch in ipairs(utf8chars(text)) do out[#out+1] = ch end\n    return out\nend\nfunction R.utf8_slice(text,first,last)\n    assert(type(text)=='string','utf8_slice expects a string')\n    local chars = utf8chars(text)\n    local i = first and tonumber(R.numberKey(first)) or 0\n    local j = last and tonumber(R.numberKey(last)) or #chars\n    assert(i >= 0 and j >= i and j <= #chars,'utf8_slice out of bounds')\n    local out = {}\n    for p=i+1,j do out[#out+1] = chars[p] end\n    return table.concat(out)\nend\n\n-- ---- Option and Result ----\nfunction R.is_some(v) return is_some(v) end\nfunction R.is_none(v) return v == R.None end\nfunction R.is_ok(v) return is_ok(v) end\nfunction R.is_err(v) return is_err(v) end\nfunction R.ok(v)\n    if is_ok(v) then return R.Some(v[1]) end\n    if is_err(v) then return R.None end\n    if v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.err(v)\n    if is_err(v) then return R.Some(v[1]) end\n    if is_ok(v) then return R.None end\n    error('expected Result')\nend\nfunction R.unwrap(v)\n    if present(v) then return v[1] end\n    if v == R.None then error('called unwrap on None') end\n    if is_err(v) then error('called unwrap on Err: '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.unwrap_err(v)\n    if is_err(v) then return v[1] end\n    if is_ok(v) then error('called unwrap_err on Ok: '..R.str(v[1])) end\n    error('expected Result')\nend\nfunction R.expect(v,text)\n    if present(v) then return v[1] end\n    local msg = message(text)\n    if v == R.None then error(msg..': None') end\n    if is_err(v) then error(msg..': '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.expect_err(v,text)\n    if is_err(v) then return v[1] end\n    local msg = message(text)\n    if is_ok(v) then error(msg..': Ok('..R.str(v[1])..')') end\n    error('expected Result')\nend\nfunction R.unwrap_or(v,fallback)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.unwrap_or_else(v,fn)\n    if present(v) then return v[1] end\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.map_err(v,fn)\n    if is_err(v) then return R.Err(fn(v[1])) end\n    if is_ok(v) or v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.and_then(v,fn)\n    if v == R.None or is_err(v) then return v end\n    if present(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.or_else(v,fn)\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    if present(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.option_or(v,fallback)\n    if present(v) then return v end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.ok_or(v,err)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(err) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.ok_or_else(v,fn)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(fn()) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.is_some_and(v,predicate)\n    if not is_some(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.is_ok_and(v,predicate)\n    if not is_ok(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.inspect(v,fn)\n    if present(v) then fn(v[1]) end\n    return v\nend\nfunction R.map_or(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.map_or_else(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None then return fallback() end\n    if is_err(v) then return fallback(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.flatten(v)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return v end\n    error('expected Option or Result')\nend\n\n-- ---- collections ----\nfunction R.flat_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        for nested in R.iter(fn(value)) do out[#out+1] = nested end\n    end\n    return out\nend\nfunction R.filter_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        local mapped = fn(value)\n        if is_some(mapped) then out[#out+1] = mapped[1] end\n    end\n    return out\nend\nfunction R.partition(items,predicate)\n    local yes,no = R.list(),R.list()\n    for value in R.iter(items) do\n        if predicate(value) then yes[#yes+1] = value else no[#no+1] = value end\n    end\n    return R.tuple(yes,no)\nend\nfunction R.group_by(items,keyfn)\n    local out = R.map('',{})\n    for value in R.iter(items) do\n        local key = keyfn(value)\n        local bucket = R.get(out,key)\n        if bucket == nil then bucket = R.list(); R.set(out,key,bucket) end\n        bucket[#bucket+1] = value\n    end\n    return out\nend\nfunction R.unique(items)\n    local out = R.list()\n    for value in R.iter(items) do\n        local exists = false\n        for _,seen in ipairs(out) do if R.eq(seen,value) then exists = true; break end end\n        if not exists then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.take(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'take count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then break end\n        out[#out+1] = value; i = i + 1\n    end\n    return out\nend\nfunction R.skip(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'skip count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then out[#out+1] = value end\n        i = i + 1\n    end\n    return out\nend\nfunction R.take_while(items,predicate)\n    local out = R.list()\n    for value in R.iter(items) do\n        if not predicate(value) then break end\n        out[#out+1] = value\n    end\n    return out\nend\nfunction R.skip_while(items,predicate)\n    local out, keeping = R.list(),false\n    for value in R.iter(items) do\n        if not keeping and not predicate(value) then keeping = true end\n        if keeping then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.min_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) < 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.max_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) > 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.sort_by(items,keyfn)\n    local out = R.collect(items)\n    local keyed = {}\n    for i,value in ipairs(out) do keyed[i] = {value=value, key=keyfn(value), index=i} end\n    table.sort(keyed,function(a,b)\n        local c = order(a.key,b.key)\n        if c ~= 0 then return c < 0 end\n        return a.index < b.index\n    end)\n    for i,item in ipairs(keyed) do out[i] = item.value end\n    return out\nend\nfunction R.index_of(items,value) return R.find(items,value) end\nfunction R.sum_by(items,fn)\n    local sum = 0\n    for value in R.iter(items) do sum = R.arith('+',sum,fn(value)) end\n    return sum\nend\n\n-- ---- maps ----\nfunction R.entries(m)\n    assert(type(m)=='table' and m.entries,'entries expects a Map')\n    local out = R.list()\n    for tuple in R.iter(m) do out[#out+1] = tuple end\n    return out\nend\nfunction R.has_key(m,key)\n    assert(type(m)=='table' and m.entries,'has_key expects a Map')\n    return R.get(m,key) ~= nil\nend\nfunction R.get_or(m,key,fallback)\n    local value = R.get(m,key)\n    if value == nil then return fallback end\n    return value\nend\nfunction R.merge(a,b)\n    assert(type(a)=='table' and a.entries and type(b)=='table' and b.entries,'merge expects Maps')\n    local name = a.kind == 'Map' and '' or a.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(a.order) do R.set(out,e.key,e.value) end\n    for _,e in ipairs(b.order) do R.set(out,e.key,e.value) end\n    return out\nend\nfunction R.map_values(m,fn)\n    assert(type(m)=='table' and m.entries,'map_values expects a Map')\n    local name = m.kind == 'Map' and '' or m.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(m.order) do R.set(out,e.key,fn(e.value)) end\n    return out\nend\nfunction R.put(m,key,value)\n    assert(type(m)=='table' and m.entries,'put expects a Map')\n    R.set(m,key,value)\n    return m\nend\nfunction R.update(m,key,fn)\n    assert(type(m)=='table' and m.entries,'update expects a Map')\n    local current = R.get(m,key)\n    if current == nil then return m end\n    R.set(m,key,fn(current))\n    return m\nend\n\n-- ---- files, environment and paths ----\nlocal function io_available() return type(io)=='table' and io.open ~= nil end\nfunction R.cli_args()\n    local out = R.list()\n    if type(arg) ~= 'table' then return out end\n    local n = 0\n    for k in pairs(arg) do if type(k)=='number' and k > n then n = k end end\n    for i=1,n do out[#out+1] = tostring(arg[i]) end\n    return out\nend\nfunction R.env(name)\n    assert(type(name)=='string','env expects a variable name')\n    local ok,value = pcall(function() return os.getenv(name) end)\n    if not ok or value == nil then return R.None end\n    return R.Some(value)\nend\nfunction R.read_file(path)\n    assert(type(path)=='string','read_file expects a path')\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'rb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local data = f:read('*a')\n    f:close()\n    if data == nil then return R.Err('cannot read file') end\n    return R.Ok(data)\nend\nfunction R.write_file(path,data)\n    assert(type(path)=='string','write_file expects a path')\n    if type(data) ~= 'string' then data = R.str(data) end\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'wb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local ok,writeErr = f:write(data)\n    f:close()\n    if not ok then return R.Err(writeErr or 'cannot write file') end\n    return R.Ok(true)\nend\nfunction R.read_stdin()\n    if type(io) ~= 'table' or io.read == nil then return R.Err('io library unavailable') end\n    local data = io.read('*a')\n    if data == nil then return R.Err('cannot read stdin') end\n    return R.Ok(data)\nend\nfunction R.exit(code)\n    local n = code and tonumber(R.numberKey(code)) or 0\n    if os and os.exit then os.exit(n) end\n    return R.None\nend\nfunction R.path_join(a,b)\n    assert(type(a)=='string' and type(b)=='string','path_join expects strings')\n    if b:sub(1,1) == '/' or a == '' then return b end\n    if b == '' then return a end\n    if a:sub(-1) == '/' then return a..b end\n    return a..'/'..b\nend\nfunction R.path_dirname(path)\n    assert(type(path)=='string','path_dirname expects a string')\n    local trimmed = path:gsub('/+$','')\n    local i = trimmed:match('^.*()/')\n    if not i then return '.' end\n    if i == 1 then return '/' end\n    return trimmed:sub(1,i-1)\nend\nfunction R.path_basename(path)\n    assert(type(path)=='string','path_basename expects a string')\n    local trimmed = path:gsub('/+$','')\n    return trimmed:match('([^/]*)$') or ''\nend\nfunction R.path_ext(path)\n    assert(type(path)=='string','path_ext expects a string')\n    local base = path:match('([^/]*)$') or ''\n    local dot = base:match('()%.')\n    while dot do\n        local nextDot = base:match('()%.',dot+1)\n        if not nextDot then break end\n        dot = nextDot\n    end\n    if not dot or dot == 1 then return '' end\n    return base:sub(dot)\nend\nend\n\n\ndo\nlocal unpack = table.unpack or unpack\nlocal function wrap(lib,name)\n    return function(...)\n        local fn=assert(lib and lib[name], 'Lua library function unavailable: '..name)\n        local args = {...}\n        for i=1,#args do\n            local v=args[i]\n            if type(v)=='table' and R.numeric(v) then\n                args[i]=tonumber(R.numberKey(v))\n            end\n        end\n        local result = fn(unpack(args))\n        if result == nil then return R.None end\n        return result\n    end\nend\nR.Lua = {__module=true}\nR.Lua.string={__module=true}\nR.Lua.string.len=wrap(string,\"len\")\nR.Lua.string.lower=wrap(string,\"lower\")\nR.Lua.string.upper=wrap(string,\"upper\")\nR.Lua.string.reverse=wrap(string,\"reverse\")\nR.Lua.string.sub=wrap(string,\"sub\")\nR.Lua.string.rep=wrap(string,\"rep\")\nR.Lua.string.char=wrap(string,\"char\")\nR.Lua.string.format=wrap(string,\"format\")\nR.Lua.string.find=wrap(string,\"find\")\nR.Lua.string.match=wrap(string,\"match\")\nR.Lua.string.gmatch=wrap(string,\"gmatch\")\nR.Lua.string.gsub=wrap(string,\"gsub\")\nR.Lua.string.byte=wrap(string,\"byte\")\nR.Lua.math={__module=true}\nR.Lua.math.abs=wrap(math,\"abs\")\nR.Lua.math.ceil=wrap(math,\"ceil\")\nR.Lua.math.floor=wrap(math,\"floor\")\nR.Lua.math.sqrt=wrap(math,\"sqrt\")\nR.Lua.math.exp=wrap(math,\"exp\")\nR.Lua.math.log=wrap(math,\"log\")\nR.Lua.math.sin=wrap(math,\"sin\")\nR.Lua.math.cos=wrap(math,\"cos\")\nR.Lua.math.tan=wrap(math,\"tan\")\nR.Lua.math.rad=wrap(math,\"rad\")\nR.Lua.math.deg=wrap(math,\"deg\")\nR.Lua.math.min=wrap(math,\"min\")\nR.Lua.math.max=wrap(math,\"max\")\nR.Lua.math.fmod=wrap(math,\"fmod\")\nR.Lua.math.modf=function(x) local a,c=math.modf(tonumber(R.numberKey(x)) or x); return R.tuple(a,c) end\nR.Lua.math.random=wrap(math,\"random\")\nR.Lua.math.randomseed=wrap(math,\"randomseed\")\nR.Lua.table={__module=true}\nR.Lua.table.concat=wrap(table,\"concat\")\nR.Lua.table.insert=wrap(table,\"insert\")\nR.Lua.table.remove=wrap(table,\"remove\")\nR.Lua.table.sort=wrap(table,\"sort\")\nR.Lua.table.pack=wrap(table,\"pack\")\nR.Lua.os={__module=true}\nR.Lua.os.clock=wrap(os,\"clock\")\nR.Lua.os.time=wrap(os,\"time\")\nR.Lua.os.date=wrap(os,\"date\")\nend\n\n\ndo\n-- R.typed asserts on mismatch and can return false on success.\nfunction R.patternTyped(v,t,G)\n    local ok = pcall(R.typed,v,t,G)\n    return ok\nend\nfunction R.patternShape(v,tag)\n    return not v.entries and (v.tag==true)==tag\nend\nfunction R.patternMap(v,name)\n    return type(v)=='table' and v.entries~=nil and (name=='' or R.is(v,name))\nend\nfunction R.patternList(v,n)\n    return R.is(v,'List') and R.len(v)>=n\nend\nfunction R.patternPrefix(v,p)\n    return type(v)=='string' and v:sub(1,#p)==p\nend\nfunction R.patternAfter(v,p)\n    return v:sub(#p+1)\nend\nfunction R.patternArgs(a,k,names,rest,kw)\n    if not rest and #a>#names then return false end\n    local used={}\n    local count=0\n    for i,name in ipairs(names) do\n        if i<=#a then\n            if name and R.get(k,name)~=nil then return false end\n        else\n            if not name or used[name] or R.get(k,name)==nil then return false end\n            used[name]=true\n            count=count+1\n        end\n    end\n    return kw or count==R.len(k)\nend\nfunction R.patternArg(a,k,i,name)\n    if i<#a then return R.get(a,i) end\n    return R.get(k,name)\nend\nfunction R.patternRest(a,n)\n    local t=R.list()\n    for i=n+1,#a do t[#t+1]=a[i] end\n    return t\nend\nfunction R.patternKeys(k,names)\n    local used,t={},R.map('',{})\n    for _,name in ipairs(names) do if name then used[name]=true end end\n    for _,e in ipairs(k.order) do\n        if not used[e.key] then R.set(t,e.key,e.value) end\n    end\n    return t\nend\nend\n\nlocal P = {}\nP[\"filter\"] = R.fn(\"filter\",assert(R[\"filter\"]),\"Keep the elements for which predicate returns true. Returns a new list in encounter order and leaves the input unchanged.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2, 3].filter(|n|{n > 1})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 3]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"map\"] = R.fn(\"map\",assert(R[\"transform\"]),\"Apply transform to each element and return the results in a new list.\\n\\nExample: "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[1, 2].map(|n|{n * 2})"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96")))," returns "),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),"[2, 4]"),R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("96"))),".\")\nP[\"transform\"] = R.fn(\"transform\",assert(R[\"transform\"]),\"Apply a function to each element and collect the results in order.\")\nP[\"size\"] = R.fn(\"size\",assert(R[\"size\"]),\"Count the elements in a collection, entries in a map, or bytes in a string.\")\nP[\"len\"] = R.fn(\"len\",assert(R[\"len\"]),\"Return the number of elements, map entries, or string bytes.\")\nP[\"empty\"] = R.fn(\"empty\",assert(R[\"empty\"]),\"Return true if the collection has no elements.\")\nP[\"all\"] = R.fn(\"all\",assert(R[\"all\"]),\"Return true if every element satisfies predicate. An empty input returns true.\")\nP[\"any\"] = R.fn(\"any\",assert(R[\"any\"]),\"Return true as soon as an element satisfies predicate. An empty input returns false.\")\nP[\"for_each\"] = R.fn(\"for_each\",assert(R[\"for_each\"]),\"Call action once for each element in iteration order.\")\nP[\"sum\"] = R.fn(\"sum\",assert(R[\"sum\"]),\"Add all elements, starting from zero.\")\nP[\"reduce\"] = R.fn(\"reduce\",assert(R[\"reduce\"]),\"Combine elements from left to right. Without an initial value the first element becomes the accumulator.\")\nP[\"fold\"] = R.fn(\"fold\",assert(R[\"fold\"]),\"Start with initial and call combine(accumulator, element) for each element.\")\nP[\"collect\"] = R.fn(\"collect\",assert(R[\"collect\"]),\"Copy an iterable into a new list, consuming an iterator if supplied.\")\nP[\"enumerate\"] = R.fn(\"enumerate\",assert(R[\"enumerate\"]),\"Yield (index, element) pairs. The first index defaults to zero.\")\nP[\"range\"] = R.fn(\"range\",assert(R[\"range\"]),\"Yield numbers up to but excluding stop. Start defaults to zero and step to one. The step must be nonzero.\")\nP[\"zip\"] = R.fn(\"zip\",assert(R[\"zip\"]),\"Pair corresponding elements in order, stopping at the shorter input.\")\nP[\"keys\"] = R.fn(\"keys\",assert(R[\"keys\"]),\"Return the keys in insertion order.\")\nP[\"values\"] = R.fn(\"values\",assert(R[\"values\"]),\"Return the values in key insertion order.\")\nP[\"at\"] = R.fn(\"at\",assert(R[\"at\"]),\"Return the element at a zero-based index. An invalid index raises an error.\")\nP[\"front\"] = R.fn(\"front\",assert(R[\"front\"]),\"Return the first element. An empty list raises an error.\")\nP[\"back\"] = R.fn(\"back\",assert(R[\"back\"]),\"Return the last element. An empty list raises an error.\")\nP[\"capacity\"] = R.fn(\"capacity\",assert(R[\"capacity\"]),\"Return the logical capacity, which is at least the current size.\")\nP[\"reserve\"] = R.fn(\"reserve\",assert(R[\"reserve\"]),\"Raise the logical capacity to at least count without changing the size.\")\nP[\"shrink_to_fit\"] = R.fn(\"shrink_to_fit\",assert(R[\"shrink_to_fit\"]),\"Set the logical capacity to the current size and return the same list.\")\nP[\"insert\"] = R.fn(\"insert\",assert(R[\"insert\"]),\"Insert value before the zero-based index and return the modified list.\")\nP[\"push_back\"] = R.fn(\"push_back\",assert(R[\"push_back\"]),\"Append value in place and return the same list.\")\nP[\"push_front\"] = R.fn(\"push_front\",assert(R[\"push_front\"]),\"Insert value at the beginning and return the modified list.\")\nP[\"push\"] = R.fn(\"push\",assert(R[\"push_back\"]),\"Append value in place. Alias for push_back.\")\nP[\"append\"] = R.fn(\"append\",assert(R[\"push_back\"]),\"Append one value and return the modified list.\")\nP[\"emplace_back\"] = R.fn(\"emplace_back\",assert(R[\"push_back\"]),\"Append one value in place. Alias for push_back.\")\nP[\"remove\"] = R.fn(\"remove\",assert(R[\"remove\"]),\"Remove and return the element at a zero-based index.\")\nP[\"pop_back\"] = R.fn(\"pop_back\",assert(R[\"pop_back\"]),\"Remove and return the last element. An empty list raises an error.\")\nP[\"pop_front\"] = R.fn(\"pop_front\",assert(R[\"pop_front\"]),\"Remove and return the first element. An empty list raises an error.\")\nP[\"pop\"] = R.fn(\"pop\",assert(R[\"pop_back\"]),\"Remove and return the last element. Alias for pop_back.\")\nP[\"erase\"] = R.fn(\"erase\",assert(R[\"erase\"]),\"Remove a key or index, or erase the half-open interval [start, stop) in place.\")\nP[\"clear\"] = R.fn(\"clear\",assert(R[\"clear\"]),\"Remove all elements or entries and return the same collection.\")\nP[\"resize\"] = R.fn(\"resize\",assert(R[\"resize\"]),\"Change the list size in place. New positions hold fill, defaulting to None.\")\nP[\"extend\"] = R.fn(\"extend\",assert(R[\"extend\"]),\"Append every element of other and return the modified list.\")\nP[\"assign\"] = R.fn(\"assign\",assert(R[\"listAssign\"]),\"Replace the contents with elements from another iterable or count copies of value.\")\nP[\"slice\"] = R.fn(\"slice\",assert(R[\"slice\"]),\"Copy elements from start inclusive to stop exclusive. Omitted bounds default to zero and the list size.\")\nP[\"swap\"] = R.fn(\"swap\",assert(R[\"swap\"]),\"Exchange the contents of two lists or swap two indexed elements in place.\")\nP[\"reverse\"] = R.fn(\"reverse\",assert(R[\"reverse\"]),\"Reverse the list in place and return it.\")\nP[\"sort\"] = R.fn(\"sort\",assert(R[\"sort\"]),\"Sort the list in place. An optional comparator returns true when its first argument belongs before its second.\")\nP[\"sorted\"] = R.fn(\"sorted\",assert(R[\"sorted\"]),\"Return a sorted copy without changing the input. The optional comparator must not block.\")\nP[\"find_if\"] = R.fn(\"find_if\",assert(R[\"find_if\"]),\"Return the zero-based index of the first matching element, or -1 if none matches.\")\nP[\"find\"] = R.fn(\"find\",assert(R[\"find\"]),\"Return the first zero-based index of value, or -1 if absent.\")\nP[\"contains\"] = R.fn(\"contains\",assert(R[\"contains\"]),\"Test whether the collection contains value. For maps this tests key membership.\")\nP[\"count\"] = R.fn(\"count\",assert(R[\"count\"]),\"Count the elements equal to value.\")\nP[\"split\"] = R.fn(\"split\",assert(R[\"split\"]),\"Split text by a literal separator. An empty separator splits into UTF-8 characters.\")\nP[\"join\"] = R.fn(\"join\",assert(R[\"join\"]),\"Join values with a separator. With one task argument, wait for the spawned task.\")\nP[\"lower\"] = R.fn(\"lower\",assert(R[\"lower\"]),\"Convert ASCII letters to lowercase.\")\nP[\"upper\"] = R.fn(\"upper\",assert(R[\"upper\"]),\"Convert ASCII letters to uppercase.\")\nP[\"trim\"] = R.fn(\"trim\",assert(R[\"trim\"]),\"Remove leading and trailing whitespace.\")\nP[\"trim_start\"] = R.fn(\"trim_start\",assert(R[\"trim_start\"]),\"Remove leading whitespace.\")\nP[\"trim_end\"] = R.fn(\"trim_end\",assert(R[\"trim_end\"]),\"Remove trailing whitespace.\")\nP[\"starts_with\"] = R.fn(\"starts_with\",assert(R[\"starts_with\"]),\"Return true when text starts with prefix.\")\nP[\"ends_with\"] = R.fn(\"ends_with\",assert(R[\"ends_with\"]),\"Return true when text ends with suffix.\")\nP[\"replace\"] = R.fn(\"replace\",assert(R[\"replace\"]),\"Replace every plain occurrence of old with new.\")\nP[\"utf8_len\"] = R.fn(\"utf8_len\",assert(R[\"utf8_len\"]),\"Count Unicode code points in text.\")\nP[\"utf8_chars\"] = R.fn(\"utf8_chars\",assert(R[\"utf8_chars\"]),\"Split text into single UTF-8 characters.\")\nP[\"utf8_slice\"] = R.fn(\"utf8_slice\",assert(R[\"utf8_slice\"]),\"Extract a zero-based half-open slice by Unicode code points.\")\nP[\"is_some\"] = R.fn(\"is_some\",assert(R[\"is_some\"]),\"Return true when value is Some.\")\nP[\"is_none\"] = R.fn(\"is_none\",assert(R[\"is_none\"]),\"Return true when value is None.\")\nP[\"is_ok\"] = R.fn(\"is_ok\",assert(R[\"is_ok\"]),\"Return true when value is Ok.\")\nP[\"is_err\"] = R.fn(\"is_err\",assert(R[\"is_err\"]),\"Return true when value is Err.\")\nP[\"ok\"] = R.fn(\"ok\",assert(R[\"ok\"]),\"Convert a Result to Option: Ok(x) becomes Some(x), Err becomes None.\")\nP[\"err\"] = R.fn(\"err\",assert(R[\"err\"]),\"Convert a Result to Option: Err(e) becomes Some(e), Ok becomes None.\")\nP[\"unwrap\"] = R.fn(\"unwrap\",assert(R[\"unwrap\"]),\"Unwrap Ok or Some, raising an error for Err or None.\")\nP[\"unwrap_err\"] = R.fn(\"unwrap_err\",assert(R[\"unwrap_err\"]),\"Unwrap the error of Err, raising an error for Ok.\")\nP[\"expect\"] = R.fn(\"expect\",assert(R[\"expect\"]),\"Unwrap Ok or Some, raising message with the failing value otherwise.\")\nP[\"expect_err\"] = R.fn(\"expect_err\",assert(R[\"expect_err\"]),\"Unwrap Err, raising message with Ok otherwise.\")\nP[\"unwrap_or\"] = R.fn(\"unwrap_or\",assert(R[\"unwrap_or\"]),\"Return the contained value, or fallback for Err and None.\")\nP[\"unwrap_or_else\"] = R.fn(\"unwrap_or_else\",assert(R[\"unwrap_or_else\"]),\"Return the contained value, or call fallback lazily for Err or None.\")\nP[\"map_err\"] = R.fn(\"map_err\",assert(R[\"map_err\"]),\"Transform an Err value, leaving Ok and Option values unchanged.\")\nP[\"and_then\"] = R.fn(\"and_then\",assert(R[\"and_then\"]),\"Chain Option or Result computations without nested matching.\")\nP[\"or_else\"] = R.fn(\"or_else\",assert(R[\"or_else\"]),\"Return the value when present, otherwise call a fallback producing a value.\")\nP[\"or\"] = R.fn(\"or\",assert(R[\"option_or\"]),\"Return the value when present, otherwise return the fallback value.\")\nP[\"ok_or\"] = R.fn(\"ok_or\",assert(R[\"ok_or\"]),\"Convert None to Err(err) and Some(x) to Ok(x).\")\nP[\"ok_or_else\"] = R.fn(\"ok_or_else\",assert(R[\"ok_or_else\"]),\"Convert None to Err(fallback()) and Some(x) to Ok(x).\")\nP[\"is_some_and\"] = R.fn(\"is_some_and\",assert(R[\"is_some_and\"]),\"Return true when Some exists and satisfies predicate.\")\nP[\"is_ok_and\"] = R.fn(\"is_ok_and\",assert(R[\"is_ok_and\"]),\"Return true when Ok exists and satisfies predicate.\")\nP[\"inspect\"] = R.fn(\"inspect\",assert(R[\"inspect\"]),\"Call action on the contained value when present and return the original value.\")\nP[\"map_or\"] = R.fn(\"map_or\",assert(R[\"map_or\"]),\"Map or return a default value when Err or None.\")\nP[\"map_or_else\"] = R.fn(\"map_or_else\",assert(R[\"map_or_else\"]),\"Map or call a lazy default function when Err or None.\")\nP[\"flatten\"] = R.fn(\"flatten\",assert(R[\"flatten\"]),\"Flatten a nested Option or Result by one level.\")\nP[\"flat_map\"] = R.fn(\"flat_map\",assert(R[\"flat_map\"]),\"Map each element to an iterable and concatenate the results.\")\nP[\"filter_map\"] = R.fn(\"filter_map\",assert(R[\"filter_map\"]),\"Map elements and keep only Some results.\")\nP[\"partition\"] = R.fn(\"partition\",assert(R[\"partition\"]),\"Split elements into a tuple of passing and failing lists.\")\nP[\"group_by\"] = R.fn(\"group_by\",assert(R[\"group_by\"]),\"Group elements into a Map keyed by the result of key.\")\nP[\"unique\"] = R.fn(\"unique\",assert(R[\"unique\"]),\"Remove duplicate elements while preserving first occurrence order.\")\nP[\"take\"] = R.fn(\"take\",assert(R[\"take\"]),\"Return at most count elements from the front.\")\nP[\"skip\"] = R.fn(\"skip\",assert(R[\"skip\"]),\"Return elements after skipping the first count.\")\nP[\"take_while\"] = R.fn(\"take_while\",assert(R[\"take_while\"]),\"Take elements while predicate is true.\")\nP[\"skip_while\"] = R.fn(\"skip_while\",assert(R[\"skip_while\"]),\"Skip elements while predicate is true, then keep the rest.\")\nP[\"min_by\"] = R.fn(\"min_by\",assert(R[\"min_by\"]),\"Return Some(element) with the smallest key, or None when empty.\")\nP[\"max_by\"] = R.fn(\"max_by\",assert(R[\"max_by\"]),\"Return Some(element) with the largest key, or None when empty.\")\nP[\"sort_by\"] = R.fn(\"sort_by\",assert(R[\"sort_by\"]),\"Return a copy sorted by the key returned from keyfn.\")\nP[\"index_of\"] = R.fn(\"index_of\",assert(R[\"index_of\"]),\"Return the zero-based index of value, or -1 when absent.\")\nP[\"sum_by\"] = R.fn(\"sum_by\",assert(R[\"sum_by\"]),\"Sum values produced by fn for every element.\")\nP[\"entries\"] = R.fn(\"entries\",assert(R[\"entries\"]),\"Return key-value pairs in insertion order.\")\nP[\"has_key\"] = R.fn(\"has_key\",assert(R[\"has_key\"]),\"Return true when key exists in the map.\")\nP[\"get_or\"] = R.fn(\"get_or\",assert(R[\"get_or\"]),\"Return the value for key, or fallback when the key is absent.\")\nP[\"merge\"] = R.fn(\"merge\",assert(R[\"merge\"]),\"Return a new map containing entries of left and right; right wins on duplicates.\")\nP[\"map_values\"] = R.fn(\"map_values\",assert(R[\"map_values\"]),\"Return a new map with transform applied to each entry value.\")\nP[\"put\"] = R.fn(\"put\",assert(R[\"put\"]),\"Set a key in place and return the map.\")\nP[\"update\"] = R.fn(\"update\",assert(R[\"update\"]),\"Replace an existing value with transform(value) and return the map.\")\nP[\"abs\"] = R.fn(\"abs\",assert(R[\"abs\"]),\"Return the absolute value.\")\nP[\"min\"] = R.fn(\"min\",assert(R[\"min\"]),\"Return the smaller of two numbers.\")\nP[\"max\"] = R.fn(\"max\",assert(R[\"max\"]),\"Return the larger of two numbers.\")\nP[\"clamp\"] = R.fn(\"clamp\",assert(R[\"clamp\"]),\"Clamp x into the inclusive range [low, high].\")\nP[\"floor\"] = R.fn(\"floor\",assert(R[\"floor\"]),\"Round down to an integer.\")\nP[\"ceil\"] = R.fn(\"ceil\",assert(R[\"ceil\"]),\"Round up to an integer.\")\nP[\"round\"] = R.fn(\"round\",assert(R[\"round\"]),\"Round to the nearest integer, halves away from zero.\")\nP[\"gcd\"] = R.fn(\"gcd\",assert(R[\"gcd\"]),\"Return the greatest common divisor of two integers.\")\nP[\"divmod\"] = R.fn(\"divmod\",assert(R[\"divmod\"]),\"Return the integer quotient and remainder as a tuple.\")\nP[\"parse_int\"] = R.fn(\"parse_int\",assert(R[\"parse_int\"]),\"Parse a decimal integer, returning None when invalid.\")\nP[\"parse_decimal\"] = R.fn(\"parse_decimal\",assert(R[\"parse_decimal\"]),\"Parse a decimal number, returning None when invalid.\")\nP[\"sqrt\"] = R.fn(\"sqrt\",assert(R[\"sqrt\"]),\"Return the square root with high-precision decimal iteration.\")\nP[\"pow\"] = R.fn(\"pow\",assert(R[\"pow\"]),\"Raise x to an integer power.\")\nP[\"random\"] = R.fn(\"random\",assert(R[\"random\"]),\"Return a random decimal in [0, 1).\")\nP[\"random_int\"] = R.fn(\"random_int\",assert(R[\"random_int\"]),\"Return a random integer in [low, high].\")\nP[\"random_seed\"] = R.fn(\"random_seed\",assert(R[\"random_seed\"]),\"Seed the pseudo-random generator.\")\nP[\"cli_args\"] = R.fn(\"cli_args\",assert(R[\"cli_args\"]),\"Return command line arguments as a list of strings.\")\nP[\"env\"] = R.fn(\"env\",assert(R[\"env\"]),\"Read an environment variable as Option'Str.\")\nP[\"read_file\"] = R.fn(\"read_file\",assert(R[\"read_file\"]),\"Read a whole file as Result'Str'Str.\")\nP[\"write_file\"] = R.fn(\"write_file\",assert(R[\"write_file\"]),\"Write text to a file, returning Ok(true) or Err(message).\")\nP[\"read_stdin\"] = R.fn(\"read_stdin\",assert(R[\"read_stdin\"]),\"Read all of standard input as Result'Str'Str.\")\nP[\"exit\"] = R.fn(\"exit\",assert(R[\"exit\"]),\"Exit the process with an integer status code.\")\nP[\"path_join\"] = R.fn(\"path_join\",assert(R[\"path_join\"]),\"Join two path segments.\")\nP[\"path_dirname\"] = R.fn(\"path_dirname\",assert(R[\"path_dirname\"]),\"Return the directory portion of a path.\")\nP[\"path_basename\"] = R.fn(\"path_basename\",assert(R[\"path_basename\"]),\"Return the final component of a path.\")\nP[\"path_ext\"] = R.fn(\"path_ext\",assert(R[\"path_ext\"]),\"Return the final extension including the dot, or an empty string.\")\n\n\n") end

end
return R.None
end end
error("no matching clause for runtime_bundle") end)
v1458["runtime_bundle"] = v1459
end
local v1460 = {__module=true}
do
local v1461
v1461 = R.fn("proj_starts_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v1462 = R.patternArg(A,K,0,"s")
local v1463 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v1462),R.call(P["len"],v1463)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1462,R.num("1"),R.call(P["len"],v1463)),v1463)) end

end
return R.None
end end
error("no matching clause for proj_starts_with") end)
v1460["proj_starts_with"] = v1461
local v1464
v1464 = R.fn("proj_trim",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1465 = R.patternArg(A,K,0,"s")

do
local v1466 = R.num("1")
local v1467 = R.call(P["len"],v1465)
while (R.bin("<=",v1466,v1467) and ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1465,v1466),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1465,v1466),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1465,v1466),R.num("13")))) do
v1466 = R.assign(v1466,R.bin("+",v1466,R.num("1")))
end
while (R.bin(">=",v1467,v1466) and ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1465,v1467),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1465,v1467),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1465,v1467),R.num("13")))) do
v1467 = R.assign(v1467,R.bin("-",v1467,R.num("1")))
end
if R.bin("<",v1467,v1466) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1465,v1466,v1467) end

end
return R.None
end end
error("no matching clause for proj_trim") end)
v1460["proj_trim"] = v1464
local v1468
v1468 = R.fn("proj_split_lines",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1469 = R.patternArg(A,K,0,"src")

do
local v1470 = R.list()
local v1471 = R.num("1")
local v1472 = R.num("1")
local v1473 = R.call(P["len"],v1469)
while R.bin("<=",v1472,v1473) do
local v1474 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1469,v1472)
if (R.bin("==",v1474,R.num("10")) or R.bin("==",v1474,R.num("13"))) then
R.call(P["push_back"],v1470,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1469,v1471,R.bin("-",v1472,R.num("1"))))
if ((R.bin("==",v1474,R.num("13")) and R.bin("<=",R.bin("+",v1472,R.num("1")),v1473)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1469,R.bin("+",v1472,R.num("1"))),R.num("10"))) then
v1472 = R.assign(v1472,R.bin("+",v1472,R.num("1")))
end
v1471 = R.assign(v1471,R.bin("+",v1472,R.num("1")))
end
v1472 = R.assign(v1472,R.bin("+",v1472,R.num("1")))
end
if R.bin("<=",v1471,v1473) then
R.call(P["push_back"],v1470,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1469,v1471,v1473))
end
do return v1470 end

end
return R.None
end end
error("no matching clause for proj_split_lines") end)
v1460["proj_split_lines"] = v1468
local v1475
v1475 = R.fn("proj_find_byte",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","target","from"},false,false) then
local v1476 = R.patternArg(A,K,0,"s")
local v1477 = R.patternArg(A,K,1,"target")
local v1478 = R.patternArg(A,K,2,"from")

do
local v1479 = v1478
local v1480 = R.call(P["len"],v1476)
while R.bin("<=",v1479,v1480) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1476,v1479),v1477) then
do return v1479 end
end
v1479 = R.assign(v1479,R.bin("+",v1479,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_byte") end)
v1460["proj_find_byte"] = v1475
local v1481
v1481 = R.fn("proj_find_sub",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","needle"},false,false) then
local v1482 = R.patternArg(A,K,0,"s")
local v1483 = R.patternArg(A,K,1,"needle")

do
local v1484 = R.call(P["len"],v1482)
local v1485 = R.call(P["len"],v1483)
if R.bin("==",v1485,R.num("0")) then
do return R.num("1") end
end
local v1486 = R.num("1")
while R.bin("<=",R.bin("-",R.bin("+",v1486,v1485),R.num("1")),v1484) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1482,v1486,R.bin("-",R.bin("+",v1486,v1485),R.num("1"))),v1483) then
do return v1486 end
end
v1486 = R.assign(v1486,R.bin("+",v1486,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_sub") end)
v1460["proj_find_sub"] = v1481
local v1487
v1487 = R.fn("proj_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1488 = R.patternArg(A,K,0,"s")

do
local v1489 = R.call(v1475,v1488,R.num("34"),R.num("1"))
if R.bin("<",v1489,R.num("0")) then
do return "" end
end
local v1490 = R.call(v1475,v1488,R.num("34"),R.bin("+",v1489,R.num("1")))
if R.bin("<",v1490,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1488,R.bin("+",v1489,R.num("1")),R.bin("-",v1490,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_quoted") end)
v1460["proj_quoted"] = v1487
local v1491
v1491 = R.fn("proj_all_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1492 = R.patternArg(A,K,0,"s")

do
local v1493 = R.list()
local v1494 = R.num("1")
local v1495 = R.call(P["len"],v1492)
while R.bin("<=",v1494,v1495) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1492,v1494),R.num("34")) then
local v1496 = R.call(v1475,v1492,R.num("34"),R.bin("+",v1494,R.num("1")))
if R.bin("<",v1496,R.num("0")) then
do return v1493 end
end
R.call(P["push_back"],v1493,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1492,R.bin("+",v1494,R.num("1")),R.bin("-",v1496,R.num("1"))))
v1494 = R.assign(v1494,R.bin("+",v1496,R.num("1")))
else
v1494 = R.assign(v1494,R.bin("+",v1494,R.num("1")))
end
end
do return v1493 end

end
return R.None
end end
error("no matching clause for proj_all_quoted") end)
v1460["proj_all_quoted"] = v1491
local v1497
v1497 = R.fn("proj_attr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"rest","key"},false,false) then
local v1498 = R.patternArg(A,K,0,"rest")
local v1499 = R.patternArg(A,K,1,"key")

do
local v1500 = R.call(v1481,v1498,v1499)
if R.bin("<",v1500,R.num("0")) then
do return "" end
end
local v1501 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1498,R.bin("+",v1500,R.call(P["len"],v1499)),R.call(P["len"],v1498))
local v1502 = R.call(v1475,v1501,R.num("61"),R.num("1"))
if R.bin("<",v1502,R.num("0")) then
do return "" end
end
do return R.call(v1487,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1501,R.bin("+",v1502,R.num("1")),R.call(P["len"],v1501))) end

end
return R.None
end end
error("no matching clause for proj_attr") end)
v1460["proj_attr"] = v1497
local v1503
v1503 = R.fn("parse_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1504 = R.patternArg(A,K,0,"src")

do
local v1505 = ""
local v1506 = R.list()
local v1507 = R.list()
local v1508 = R.list()
local v1509 = ""
for v1510 in R.iter(R.call(v1468,v1504)) do
if true then
local v1511 = v1510

local v1512 = R.call(v1464,v1511)
if R.bin("==",R.call(P["len"],v1512),R.num("0")) then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1512,R.num("1"),R.num("1")),"#") then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1512,R.num("1"),R.num("1")),"[") then
local v1513 = R.call(v1475,v1512,R.num("93"),R.num("2"))
if R.bin(">",v1513,R.num("0")) then
v1509 = R.assign(v1509,R.call(v1464,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1512,R.num("2"),R.bin("-",v1513,R.num("1")))))
end
elseif R.call(v1461,v1512,"module") then
local v1514 = R.call(v1475,v1512,R.num("61"),R.num("1"))
if R.bin(">",v1514,R.num("0")) then
v1505 = R.assign(v1505,R.call(v1487,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1512,R.bin("+",v1514,R.num("1")),R.call(P["len"],v1512))))
end
elseif R.bin("==",v1509,"dependencies") then
local v1515 = R.call(v1475,v1512,R.num("61"),R.num("1"))
if R.bin(">",v1515,R.num("0")) then
local v1516 = R.call(v1464,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1512,R.num("1"),R.bin("-",v1515,R.num("1"))))
local v1517 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1512,R.bin("+",v1515,R.num("1")),R.call(P["len"],v1512))
R.call(P["push_back"],v1506,R.list(v1516,R.call(v1497,v1517,"git"),R.call(v1497,v1517,"version"),R.call(v1497,v1517,"kind"),R.call(v1497,v1517,"entry")))
end
elseif R.bin("==",v1509,"replace") then
local v1518 = R.call(v1475,v1512,R.num("61"),R.num("1"))
if R.bin(">",v1518,R.num("0")) then
local v1519 = R.call(v1487,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1512,R.num("1"),R.bin("-",v1518,R.num("1"))))
local v1520 = R.call(v1487,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1512,R.bin("+",v1518,R.num("1")),R.call(P["len"],v1512)))
R.call(P["push_back"],v1507,R.list(v1519,v1520))
end
elseif R.bin("==",v1509,"workspace") then
if R.call(v1461,v1512,"members") then
local v1521 = R.call(v1475,v1512,R.num("61"),R.num("1"))
if R.bin(">",v1521,R.num("0")) then
for v1522 in R.iter(R.call(v1491,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1512,R.bin("+",v1521,R.num("1")),R.call(P["len"],v1512)))) do
if true then
local v1523 = v1522

R.call(P["push_back"],v1508,v1523)
end end
end
end
end
end end
do return R.list(v1505,v1506,v1507,v1508) end

end
return R.None
end end
error("no matching clause for parse_manifest") end)
v1460["parse_manifest"] = v1503
local v1524
v1524 = R.fn("project_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1525 = R.patternArg(A,K,0,"root")

do
local v1526 = R.call(P["read_file"],R.bin("+",v1525,"/simp.toml"))
if R.call(P["is_err"],v1526) then
do return R.list() end
end
do return R.call(v1503,R.call(P["unwrap"],v1526)) end

end
return R.None
end end
error("no matching clause for project_manifest") end)
v1460["project_manifest"] = v1524
local v1527
v1527 = R.fn("project_is_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"path"},false,false) then
local v1528 = R.patternArg(A,K,0,"path")

do
do return (not R.call(P["is_err"],R.call(P["read_file"],R.bin("+",v1528,"/simp.toml")))) end

end
return R.None
end end
error("no matching clause for project_is_dir") end)
v1460["project_is_dir"] = v1527
local v1529
v1529 = R.fn("project_entry_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1530 = R.patternArg(A,K,0,"root")

do
local v1531 = R.call(P["read_file"],R.bin("+",v1530,"/src/main.simp"))
local v1532 = R.call(P["read_file"],R.bin("+",v1530,"/src/lib.simp"))
if (not R.call(P["is_err"],v1531)) then
if (not R.call(P["is_err"],v1532)) then
do return R.bin("+",R.bin("+",R.call(P["unwrap"],v1532),"\n"),R.call(P["unwrap"],v1531)) end
end
do return R.call(P["unwrap"],v1531) end
end
if (not R.call(P["is_err"],v1532)) then
do return R.call(P["unwrap"],v1532) end
end
R.call(v322["fail"],"project has neither src/main.simp nor src/lib.simp")
do return "" end

end
return R.None
end end
error("no matching clause for project_entry_source") end)
v1460["project_entry_source"] = v1529
local v1533
v1533 = R.fn("project_lookup_local",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"local_dirs","repo"},false,false) then
local v1534 = R.patternArg(A,K,0,"local_dirs")
local v1535 = R.patternArg(A,K,1,"repo")

do
local v1536 = R.bin("-",R.call(P["len"],v1534),R.num("1"))
while R.bin(">=",v1536,R.num("0")) do
if R.bin("==",R.get(R.get(v1534,v1536),R.num("0")),v1535) then
do return R.get(R.get(v1534,v1536),R.num("1")) end
end
v1536 = R.assign(v1536,R.bin("-",v1536,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for project_lookup_local") end)
v1460["project_lookup_local"] = v1533
local v1537
v1537 = R.fn("project_parse_units",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dir","ctx"},false,false) then
local v1538 = R.patternArg(A,K,0,"src")
local v1539 = R.patternArg(A,K,1,"dir")
local v1540 = R.patternArg(A,K,2,"ctx")

do
local v1541 = R.call(v271["lex"],v1538)
local v1542 = R.list(v1541,R.num("0"),false,R.list())
local v1543 = R.call(v322["parse_program"],v1542)
R.call(v630["resolve_uses"],v1543,v1539,v1540)
do return v1543 end

end
return R.None
end end
error("no matching clause for project_parse_units") end)
v1460["project_parse_units"] = v1537
local v1544
v1544 = R.fn("project_load_packages",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","ctx"},false,false) then
local v1545 = R.patternArg(A,K,0,"root")
local v1546 = R.patternArg(A,K,1,"manifest")
local v1547 = R.patternArg(A,K,2,"ctx")

do
local v1548 = R.list()
for v1549 in R.iter(R.get(v1546,R.num("3"))) do
if true then
local v1550 = v1549

local v1551 = R.bin("+",R.bin("+",v1545,"/"),v1550)
local v1552 = R.call(v1524,v1551)
if (R.bin(">",R.call(P["len"],v1552),R.num("0")) and R.bin("!=",R.get(v1552,R.num("0")),"")) then
R.call(P["push_back"],v1548,R.list(R.get(v1552,R.num("0")),v1551))
end
end end
for v1553 in R.iter(R.get(v1546,R.num("2"))) do
if true then
local v1554 = v1553

R.call(P["push_back"],v1548,R.list(R.get(v1554,R.num("0")),R.bin("+",R.bin("+",v1545,"/"),R.get(v1554,R.num("1")))))
end end
local v1555 = R.list()
for v1556 in R.iter(R.get(v1546,R.num("1"))) do
if true then
local v1557 = v1556

local v1558 = R.get(v1557,R.num("0"))
local v1559 = R.get(v1557,R.num("1"))
local v1560 = R.get(v1557,R.num("3"))
if (R.bin("==",v1560,"lua") or R.bin("==",v1560,"c")) then
R.call(v322["fail"],R.bin("+",R.bin("+","dependency ",v1558)," requires foreign build support"))
end
local v1561 = R.call(v1533,v1548,v1559)
if R.bin("==",v1561,"") then
R.call(v322["fail"],R.bin("+",R.bin("+","dependency ",v1559)," is not available locally"))
end
local v1562 = R.call(P["read_file"],R.bin("+",v1561,"/src/lib.simp"))
if R.call(P["is_err"],v1562) then
R.call(v322["fail"],R.bin("+",R.bin("+","missing package source ",v1561),"/src/lib.simp"))
end
R.call(P["push_back"],R.get(v1547,R.num("14")),v1558)
R.call(P["push_back"],v1555,R.list(v1558,R.bin("+",v1561,"/src"),R.call(P["unwrap"],v1562)))
end end
for v1563 in R.iter(v1555) do
if true then
local v1564 = v1563

local v1565 = R.call(v1537,R.get(v1564,R.num("2")),R.get(v1564,R.num("1")),v1547)
R.call(P["push_back"],R.get(v1547,R.num("3")),R.list(R.get(v1564,R.num("0")),v1565))
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_load_packages") end)
v1460["project_load_packages"] = v1544
end
local v1566
v1566 = R.fn("new_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list(R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(R.num("0")),R.list(),R.list(),R.list()) end

end
return R.None
end end
error("no matching clause for new_ctx") end)
local v1567
v1567 = R.fn("compile_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v1568 = R.patternArg(A,K,0,"input")
local v1569 = R.patternArg(A,K,1,"output")

do
local v1570 = R.call(P["read_file"],v1568)
if R.call(P["is_err"],v1570) then
R.call(v322["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v1568),": "),R.call(R["str"],R.call(P["unwrap_err"],v1570))))
end
local v1571 = R.call(P["unwrap"],v1570)
local v1572 = R.call(v271["lex"],v1571)
local v1573 = R.list(v1572,R.num("0"),false,R.list())
local v1574 = R.call(v322["parse_program"],v1573)
local v1575 = R.call(v1566)
R.call(v630["resolve_uses"],v1574,R.call(P["path_dirname"],v1568),v1575)
local v1576 = R.call(v815["gen_program"],v1574,v1575)
R.call(P["unwrap"],R.call(P["write_file"],v1569,R.bin("+",R.bin("+",R.bin("+",R.call(v1458["runtime_bundle"]),"\n"),v1576),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_file") end)
local v1577
v1577 = R.fn("compile_project",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output"},false,false) then
local v1578 = R.patternArg(A,K,0,"root")
local v1579 = R.patternArg(A,K,1,"output")

do
local v1580 = R.call(v1460["project_manifest"],v1578)
if R.bin("==",R.call(P["len"],v1580),R.num("0")) then
R.call(v322["fail"],R.bin("+","not a Simp project: ",v1578))
end
local v1581 = R.call(v1460["project_entry_source"],v1578)
local v1582 = R.call(v271["lex"],v1581)
local v1583 = R.list(v1582,R.num("0"),false,R.list())
local v1584 = R.call(v322["parse_program"],v1583)
local v1585 = R.call(v1566)
R.call(v1460["project_load_packages"],v1578,v1580,v1585)
R.call(v630["resolve_uses"],v1584,R.bin("+",v1578,"/src"),v1585)
local v1586 = R.call(v815["gen_program"],v1584,v1585)
R.call(P["unwrap"],R.call(P["write_file"],v1579,R.bin("+",R.bin("+",R.bin("+",R.call(v1458["runtime_bundle"]),"\n"),v1586),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_project") end)
local v1587
v1587 = R.fn("compile_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v1588 = R.patternArg(A,K,0,"input")
local v1589 = R.patternArg(A,K,1,"output")

do
if R.call(v1460["project_is_dir"],v1588) then
R.call(v1577,v1588,v1589)
else
R.call(v1567,v1588,v1589)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_input") end)
local v1590
v1590 = R.fn("output_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v1591 = R.patternArg(A,K,0,"input")

do
if (R.bin(">=",R.call(P["len"],v1591),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1591,R.bin("-",R.call(P["len"],v1591),R.num("4")),R.call(P["len"],v1591)),".simp")) then
do return R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1591,R.num("1"),R.bin("-",R.call(P["len"],v1591),R.num("5"))),".lua") end
end
if R.call(v1460["project_is_dir"],v1591) then
do return R.bin("+",v1591,"/main.lua") end
end
do return R.bin("+",v1591,".lua") end

end
return R.None
end end
error("no matching clause for output_name") end)
local v1592
v1592 = R.fn("check_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v1593 = R.patternArg(A,K,0,"input")

do
if R.call(v1460["project_is_dir"],v1593) then
local v1594 = R.call(v1460["project_manifest"],v1593)
local v1595 = R.call(v1460["project_entry_source"],v1593)
local v1596 = R.call(v271["lex"],v1595)
local v1597 = R.list(v1596,R.num("0"),false,R.list())
local v1598 = R.call(v322["parse_program"],v1597)
local v1599 = R.call(v1566)
R.call(v1460["project_load_packages"],v1593,v1594,v1599)
R.call(v630["resolve_uses"],v1598,R.bin("+",v1593,"/src"),v1599)
R.call(v815["gen_program"],v1598,v1599)
else
local v1600 = R.call(P["read_file"],v1593)
if R.call(P["is_err"],v1600) then
R.call(v322["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v1593),": "),R.call(R["str"],R.call(P["unwrap_err"],v1600))))
end
local v1601 = R.call(v271["lex"],R.call(P["unwrap"],v1600))
local v1602 = R.list(v1601,R.num("0"),false,R.list())
local v1603 = R.call(v322["parse_program"],v1602)
local v1604 = R.call(v1566)
R.call(v630["resolve_uses"],v1603,R.call(P["path_dirname"],v1593),v1604)
R.call(v815["gen_program"],v1603,v1604)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_input") end)
local v1605
v1605 = R.fn("run_build_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v1606 = R.patternArg(A,K,0,"args")

do
local v1607 = ""
local v1608 = R.list()
local v1609 = R.num("0")
while R.bin("<",v1609,R.call(P["len"],v1606)) do
local v1610 = R.get(v1606,v1609)
if (R.bin("==",v1610,"-o") or R.bin("==",v1610,"--output")) then
if R.bin(">=",R.bin("+",v1609,R.num("1")),R.call(P["len"],v1606)) then
R.call(v322["fail"],R.bin("+","missing output path after ",v1610))
end
v1607 = R.assign(v1607,R.get(v1606,R.bin("+",v1609,R.num("1"))))
v1609 = R.assign(v1609,R.bin("+",v1609,R.num("2")))
elseif (R.bin("==",v1610,"--bundle") or R.bin("==",v1610,"--locked")) then
v1609 = R.assign(v1609,R.bin("+",v1609,R.num("1")))
elseif (R.bin(">",R.call(P["len"],v1610),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1610,R.num("1"),R.num("2")),"--")) then
v1609 = R.assign(v1609,R.bin("+",v1609,R.num("1")))
else
R.call(P["push_back"],v1608,v1610)
v1609 = R.assign(v1609,R.bin("+",v1609,R.num("1")))
end
end
local v1611 = "."
if R.bin(">",R.call(P["len"],v1608),R.num("1")) then
R.call(v322["fail"],"usage: simpc build [--bundle] [-o OUTPUT] [INPUT]")
end
if R.bin("==",R.call(P["len"],v1608),R.num("1")) then
v1611 = R.assign(v1611,R.get(v1608,R.num("0")))
end
if R.bin("==",v1607,"") then
v1607 = R.assign(v1607,R.call(v1590,v1611))
end
R.call(v1587,v1611,v1607)
do return R["None"] end

end
return R.None
end end
error("no matching clause for run_build_cli") end)
local v1612
v1612 = R.fn("main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v1613 = R.call(P["cli_args"])
if R.bin("==",R.call(P["len"],v1613),R.num("0")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua | simpc build [-o OUTPUT] [INPUT] | simpc check [INPUT]")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
if R.bin("==",R.get(v1613,R.num("0")),"build") then
R.call(v1605,R.dot(v1613,"slice",P["slice"],R.num("1"),R.call(P["len"],v1613)))
do return R["None"] end
end
if R.bin("==",R.get(v1613,R.num("0")),"check") then
local v1614 = "."
if R.bin(">",R.call(P["len"],v1613),R.num("1")) then
v1614 = R.assign(v1614,R.get(v1613,R.num("1")))
end
R.call(v1592,v1614)
do return R["None"] end
end
if R.bin("==",R.get(v1613,R.num("0")),"-o") then
if R.bin("<",R.call(P["len"],v1613),R.num("3")) then
R.call(v322["fail"],"usage: simpc -o OUTPUT INPUT")
end
R.call(v1587,R.get(v1613,R.num("2")),R.get(v1613,R.num("1")))
do return R["None"] end
end
if R.bin("<",R.call(P["len"],v1613),R.num("2")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
R.call(v1587,R.get(v1613,R.num("0")),R.get(v1613,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for main") end)
R.call(v1612)

end
