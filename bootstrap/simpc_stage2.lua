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



simp_Lexer__is_letter = R.fn("is_letter", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return (((R.bin(">=", v_c, R.num("65")) and R.bin("<=", v_c, R.num("90"))) or (R.bin(">=", v_c, R.num("97")) and R.bin("<=", v_c, R.num("122")))) or R.bin("==", v_c, R.num("95"))) end
            do return R.None end
        end
    end
    error("no matching clause for is_letter")
end)
simp_Lexer__is_digit = R.fn("is_digit", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return (R.bin(">=", v_c, R.num("48")) and R.bin("<=", v_c, R.num("57"))) end
            do return R.None end
        end
    end
    error("no matching clause for is_digit")
end)
simp_Lexer__is_space = R.fn("is_space", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return (R.bin("==", v_c, R.num("32")) or R.bin("==", v_c, R.num("9"))) end
            do return R.None end
        end
    end
    error("no matching clause for is_space")
end)
simp_Lexer__is_newline = R.fn("is_newline", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return (R.bin("==", v_c, R.num("10")) or R.bin("==", v_c, R.num("13"))) end
            do return R.None end
        end
    end
    error("no matching clause for is_newline")
end)
simp_Lexer__newline_len = R.fn("newline_len", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src", "i", "n"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_i = R.patternArg(A,K,1, "i")
            local v_n = R.patternArg(A,K,2, "n")
            if (((R.bin("<=", v_i, v_n) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), R.num("13"))) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("10"))) then
                do return R.num("2") end
            end
            do return R.num("1") end
            do return R.None end
        end
    end
    error("no matching clause for newline_len")
end)
simp_Lexer__lex_at_line_start = R.fn("lex_at_line_start", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"st"},false,false) then
            local v_st = R.patternArg(A,K,0, "st")
            if ((not R.get(v_st, R.num("3"))) or R.bin("!=", R.get(v_st, R.num("4")), R.num("0"))) then
                do return true end
            end
            local v_src = R.get(v_st, R.num("0"))
            local v_n = R.get(v_st, R.num("2"))
            local v_i = R.get(v_st, R.num("1"))
            local v_width = R.num("0")
            while (R.bin("<=", v_i, v_n) and R.call(simp_Lexer__is_space, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i))) do
                if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), R.num("9")) then
                    v_width = R.bin("+", v_width, R.num("4"))
                else
                    v_width = R.bin("+", v_width, R.num("1"))
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if R.bin(">", v_i, v_n) then
                R.set(v_st, R.num("1"), v_i)
                do return false end
            end
            local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i)
            if R.call(simp_Lexer__is_newline, v_c) then
                v_i = R.bin("+", v_i, R.call(simp_Lexer__newline_len, v_src, v_i, v_n))
                R.set(v_st, R.num("1"), v_i)
                do return false end
            end
            if ((R.bin("==", v_c, R.num("47")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("47"))) then
                while (R.bin("<=", v_i, v_n) and (not R.call(simp_Lexer__is_newline, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i)))) do
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                R.set(v_st, R.num("1"), v_i)
                do return false end
            end
            local v_indents = R.get(v_st, R.num("6"))
            local v_top = R.get(v_indents, R.bin("-", R.call(P["len"], v_indents), R.num("1")))
            if R.bin(">", v_width, v_top) then
                do local unused = R.call(P["push_back"], v_indents, v_width) end
                do local unused = R.call(P["push_back"], R.get(v_st, R.num("5")), R.list("indent", "")) end
            elseif R.bin("<", v_width, v_top) then
                while (R.bin(">", R.call(P["len"], v_indents), R.num("1")) and R.bin("<", v_width, R.get(v_indents, R.bin("-", R.call(P["len"], v_indents), R.num("1"))))) do
                    do local unused = R.call(P["remove"], v_indents, R.bin("-", R.call(P["len"], v_indents), R.num("1"))) end
                    do local unused = R.call(P["push_back"], R.get(v_st, R.num("5")), R.list("dedent", "")) end
                end
            end
            R.set(v_st, R.num("1"), v_i)
            R.set(v_st, R.num("3"), false)
            do return true end
            do return R.None end
        end
    end
    error("no matching clause for lex_at_line_start")
end)
simp_Lexer__scan_one = R.fn("scan_one", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"st"},false,false) then
            local v_st = R.patternArg(A,K,0, "st")
            local v_src = R.get(v_st, R.num("0"))
            local v_n = R.get(v_st, R.num("2"))
            local v_i = R.get(v_st, R.num("1"))
            local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i)
            if R.call(simp_Lexer__is_space, v_c) then
                R.set(v_st, R.num("1"), R.bin("+", v_i, R.num("1")))
                do return R.None end
            end
            if R.call(simp_Lexer__is_newline, v_c) then
                if R.bin("==", R.get(v_st, R.num("4")), R.num("0")) then
                    do local unused = R.call(P["push_back"], R.get(v_st, R.num("5")), R.list("nl", "\n")) end
                    R.set(v_st, R.num("3"), true)
                end
                R.set(v_st, R.num("1"), R.bin("+", v_i, R.call(simp_Lexer__newline_len, v_src, v_i, v_n)))
                do return R.None end
            end
            if ((R.bin("==", v_c, R.num("47")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("47"))) then
                local v_j = v_i
                while (R.bin("<=", v_j, v_n) and (not R.call(simp_Lexer__is_newline, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            if ((R.bin("==", v_c, R.num("47")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("42"))) then
                local v_j = R.bin("+", v_i, R.num("2"))
                while (R.bin("<=", R.bin("+", v_j, R.num("1")), v_n) and (not (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("42")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_j, R.num("1"))), R.num("47"))))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                R.set(v_st, R.num("1"), R.bin("+", v_j, R.num("2")))
                do return R.None end
            end
            if R.bin("==", v_c, R.num("34")) then
                local v_j = R.bin("+", v_i, R.num("1"))
                while R.bin("<=", v_j, v_n) do
                    local v_b = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)
                    if R.bin("==", v_b, R.num("92")) then
                        v_j = R.bin("+", v_j, R.num("2"))
                    elseif R.bin("==", v_b, R.num("34")) then
                        v_j = R.bin("+", v_j, R.num("1"))
                        do break end
                    else
                        v_j = R.bin("+", v_j, R.num("1"))
                    end
                end
                do local unused = R.call(P["push_back"], R.get(v_st, R.num("5")), R.list("str", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1"))))) end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            if R.bin("==", v_c, R.num("96")) then
                local v_j = R.bin("+", v_i, R.num("1"))
                while (R.bin("<=", v_j, v_n) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("96"))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                v_j = R.bin("+", v_j, R.num("1"))
                do local unused = R.call(P["push_back"], R.get(v_st, R.num("5")), R.list("str", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1"))))) end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            if R.call(simp_Lexer__is_digit, v_c) then
                local v_j = v_i
                while (R.bin("<=", v_j, v_n) and R.call(simp_Lexer__is_digit, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                if ((R.bin("<=", R.bin("+", v_j, R.num("1")), v_n) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("46"))) and R.call(simp_Lexer__is_digit, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_j, R.num("1"))))) then
                    v_j = R.bin("+", v_j, R.num("1"))
                    while (R.bin("<=", v_j, v_n) and R.call(simp_Lexer__is_digit, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j))) do
                        v_j = R.bin("+", v_j, R.num("1"))
                    end
                end
                if (R.bin("<=", v_j, v_n) and (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("101")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("69")))) then
                    local v_k = R.bin("+", v_j, R.num("1"))
                    if (R.bin("<=", v_k, v_n) and (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_k), R.num("43")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_k), R.num("45")))) then
                        v_k = R.bin("+", v_k, R.num("1"))
                    end
                    if (R.bin("<=", v_k, v_n) and R.call(simp_Lexer__is_digit, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_k))) then
                        v_j = v_k
                        while (R.bin("<=", v_j, v_n) and R.call(simp_Lexer__is_digit, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j))) do
                            v_j = R.bin("+", v_j, R.num("1"))
                        end
                    end
                end
                do local unused = R.call(P["push_back"], R.get(v_st, R.num("5")), R.list("num", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1"))))) end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            if ((R.bin("==", v_c, R.num("64")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.call(simp_Lexer__is_letter, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))))) then
                local v_j = R.bin("+", v_i, R.num("1"))
                while (R.bin("<=", v_j, v_n) and (R.call(simp_Lexer__is_letter, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)) or R.call(simp_Lexer__is_digit, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                do local unused = R.call(P["push_back"], R.get(v_st, R.num("5")), R.list("atom", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1"))))) end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            if R.call(simp_Lexer__is_letter, v_c) then
                local v_j = v_i
                while (R.bin("<=", v_j, v_n) and (R.call(simp_Lexer__is_letter, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)) or R.call(simp_Lexer__is_digit, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                do local unused = R.call(P["push_back"], R.get(v_st, R.num("5")), R.list("name", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1"))))) end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            local v_three = ""
            if R.bin("<=", R.bin("+", v_i, R.num("2")), v_n) then
                v_three = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("+", v_i, R.num("2")))
            end
            if R.bin("==", v_three, "...") then
                do local unused = R.call(P["push_back"], R.get(v_st, R.num("5")), R.list("op", v_three)) end
                R.set(v_st, R.num("1"), R.bin("+", v_i, R.num("3")))
                do return R.None end
            end
            local v_two = ""
            if R.bin("<=", R.bin("+", v_i, R.num("1")), v_n) then
                v_two = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("+", v_i, R.num("1")))
            end
            if ((((((((((((((R.bin("==", v_two, ":=") or R.bin("==", v_two, "=>")) or R.bin("==", v_two, "==")) or R.bin("==", v_two, "!=")) or R.bin("==", v_two, ">=")) or R.bin("==", v_two, "<=")) or R.bin("==", v_two, "&&")) or R.bin("==", v_two, "||")) or R.bin("==", v_two, "->")) or R.bin("==", v_two, "<-")) or R.bin("==", v_two, "..")) or R.bin("==", v_two, "**")) or R.bin("==", v_two, "<>")) or R.bin("==", v_two, "::")) or R.bin("==", v_two, "\\\\")) then
                do local unused = R.call(P["push_back"], R.get(v_st, R.num("5")), R.list("op", v_two)) end
                R.set(v_st, R.num("1"), R.bin("+", v_i, R.num("2")))
                do return R.None end
            end
            local v_one = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, v_i)
            if ((R.bin("==", v_one, "(") or R.bin("==", v_one, "[")) or R.bin("==", v_one, "{")) then
                R.set(v_st, R.num("4"), R.bin("+", R.get(v_st, R.num("4")), R.num("1")))
            elseif ((R.bin("==", v_one, ")") or R.bin("==", v_one, "]")) or R.bin("==", v_one, "}")) then
                R.set(v_st, R.num("4"), R.bin("-", R.get(v_st, R.num("4")), R.num("1")))
            end
            do local unused = R.call(P["push_back"], R.get(v_st, R.num("5")), R.list("op", v_one)) end
            R.set(v_st, R.num("1"), R.bin("+", v_i, R.num("1")))
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for scan_one")
end)
simp_Lexer__lex = R.fn("lex", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_st = R.list(v_src, R.num("1"), R.call(P["len"], v_src), true, R.num("0"), R.list(), R.list(R.num("0")))
            while R.bin("<=", R.get(v_st, R.num("1")), R.get(v_st, R.num("2"))) do
                local v_ready = R.call(simp_Lexer__lex_at_line_start, v_st)
                if (v_ready and R.bin("<=", R.get(v_st, R.num("1")), R.get(v_st, R.num("2")))) then
                    do local unused = R.call(simp_Lexer__scan_one, v_st) end
                end
            end
            local v_toks = R.get(v_st, R.num("5"))
            if (R.bin("==", R.call(P["len"], v_toks), R.num("0")) or R.bin("!=", R.get(R.get(v_toks, R.bin("-", R.call(P["len"], v_toks), R.num("1"))), R.num("0")), "nl")) then
                do local unused = R.call(P["push_back"], v_toks, R.list("nl", "\n")) end
            end
            local v_indents = R.get(v_st, R.num("6"))
            while R.bin(">", R.call(P["len"], v_indents), R.num("1")) do
                do local unused = R.call(P["remove"], v_indents, R.bin("-", R.call(P["len"], v_indents), R.num("1"))) end
                do local unused = R.call(P["push_back"], v_toks, R.list("dedent", "")) end
            end
            do local unused = R.call(P["push_back"], v_toks, R.list("eof", "")) end
            do return v_toks end
            do return R.None end
        end
    end
    error("no matching clause for lex")
end)
simp_Parser__fail = R.fn("fail", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"msg"},false,false) then
            local v_msg = R.patternArg(A,K,0, "msg")
            do local unused = R.call(R["print"], R.bin("+", "simpc: ", v_msg)) end
            do local unused = R.call(P["exit"], R.num("1")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for fail")
end)
simp_Parser__tk = R.fn("tk", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_toks = R.get(v_ps, R.num("0"))
            local v_p = R.get(v_ps, R.num("1"))
            if R.bin("<", v_p, R.call(P["len"], v_toks)) then
                do return R.get(v_toks, v_p) end
            end
            do return R.list("eof", "") end
            do return R.None end
        end
    end
    error("no matching clause for tk")
end)
simp_Parser__tt = R.fn("tt", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do return R.get(R.call(simp_Parser__tk, v_ps), R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for tt")
end)
simp_Parser__tk_kind = R.fn("tk_kind", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do return R.get(R.call(simp_Parser__tk, v_ps), R.num("0")) end
            do return R.None end
        end
    end
    error("no matching clause for tk_kind")
end)
simp_Parser__next_tt = R.fn("next_tt", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_toks = R.get(v_ps, R.num("0"))
            local v_p = R.bin("+", R.get(v_ps, R.num("1")), R.num("1"))
            if R.bin("<", v_p, R.call(P["len"], v_toks)) then
                do return R.get(R.get(v_toks, v_p), R.num("1")) end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for next_tt")
end)
simp_Parser__tok_at = R.fn("tok_at", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "offset"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_offset = R.patternArg(A,K,1, "offset")
            local v_toks = R.get(v_ps, R.num("0"))
            local v_p = R.bin("+", R.get(v_ps, R.num("1")), v_offset)
            if R.bin("<", v_p, R.call(P["len"], v_toks)) then
                do return R.get(v_toks, v_p) end
            end
            do return R.list("eof", "") end
            do return R.None end
        end
    end
    error("no matching clause for tok_at")
end)
simp_Parser__adv = R.fn("adv", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            R.set(v_ps, R.num("1"), R.bin("+", R.get(v_ps, R.num("1")), R.num("1")))
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for adv")
end)
simp_Parser__eat = R.fn("eat", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "text"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_text = R.patternArg(A,K,1, "text")
            if R.bin("==", R.call(simp_Parser__tt, v_ps), v_text) then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do return true end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for eat")
end)
simp_Parser__need = R.fn("need", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "text"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_text = R.patternArg(A,K,1, "text")
            if (not R.call(simp_Parser__eat, v_ps, v_text)) then
                do local unused = R.call(simp_Parser__fail, R.bin("+", R.bin("+", R.bin("+", "expected ", v_text), " got "), R.call(simp_Parser__tt, v_ps))) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for need")
end)
simp_Parser__need_kind = R.fn("need_kind", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "kind"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_kind = R.patternArg(A,K,1, "kind")
            if R.bin("!=", R.call(simp_Parser__tk_kind, v_ps), v_kind) then
                do local unused = R.call(simp_Parser__fail, R.bin("+", R.bin("+", R.bin("+", "expected ", v_kind), " token got "), R.call(simp_Parser__tk_kind, v_ps))) end
            end
            do local unused = R.call(simp_Parser__adv, v_ps) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for need_kind")
end)
simp_Parser__end_statement = R.fn("end_statement", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if R.bin("==", R.call(simp_Parser__tk_kind, v_ps), "nl") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
            elseif (R.bin(">", R.call(P["len"], v_ps), R.num("2")) and R.get(v_ps, R.num("2"))) then
                R.set(v_ps, R.num("2"), false)
            else
                do local unused = R.call(simp_Parser__need_kind, v_ps, "nl") end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for end_statement")
end)
simp_Parser__prec = R.fn("prec", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"oper"},false,false) then
            local v_oper = R.patternArg(A,K,0, "oper")
            if (R.bin("==", v_oper, "or") or R.bin("==", v_oper, "||")) then
                do return R.num("1") end
            end
            if (R.bin("==", v_oper, "and") or R.bin("==", v_oper, "&&")) then
                do return R.num("2") end
            end
            if (((((R.bin("==", v_oper, "==") or R.bin("==", v_oper, "!=")) or R.bin("==", v_oper, "<")) or R.bin("==", v_oper, "<=")) or R.bin("==", v_oper, ">")) or R.bin("==", v_oper, ">=")) then
                do return R.num("3") end
            end
            if (R.bin("==", v_oper, "+") or R.bin("==", v_oper, "-")) then
                do return R.num("4") end
            end
            if ((R.bin("==", v_oper, "*") or R.bin("==", v_oper, "/")) or R.bin("==", v_oper, "%")) then
                do return R.num("5") end
            end
            do return R.num("0") end
            do return R.None end
        end
    end
    error("no matching clause for prec")
end)
simp_Parser__parse_program = R.fn("parse_program", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_stmts = R.list()
            while R.bin("!=", R.call(simp_Parser__tk_kind, v_ps), "eof") do
                if R.bin("==", R.call(simp_Parser__tk_kind, v_ps), "nl") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                else
                    do local unused = R.call(P["push_back"], v_stmts, R.call(simp_Parser__parse_statement, v_ps)) end
                end
            end
            do return v_stmts end
            do return R.None end
        end
    end
    error("no matching clause for parse_program")
end)
simp_Parser__parse_block = R.fn("parse_block", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do local unused = R.call(simp_Parser__need_kind, v_ps, "nl") end
            do local unused = R.call(simp_Parser__need_kind, v_ps, "indent") end
            local v_stmts = R.list()
            while (R.bin("!=", R.call(simp_Parser__tk_kind, v_ps), "dedent") and R.bin("!=", R.call(simp_Parser__tk_kind, v_ps), "eof")) do
                if R.bin("==", R.call(simp_Parser__tk_kind, v_ps), "nl") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                else
                    do local unused = R.call(P["push_back"], v_stmts, R.call(simp_Parser__parse_statement, v_ps)) end
                end
            end
            do local unused = R.call(simp_Parser__need_kind, v_ps, "dedent") end
            do return v_stmts end
            do return R.None end
        end
    end
    error("no matching clause for parse_block")
end)
simp_Parser__parse_if = R.fn("parse_if", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do local unused = R.call(simp_Parser__adv, v_ps) end
            local v_branches = R.list()
            local v_cond = R.call(simp_Parser__parse_expr, v_ps)
            do local unused = R.call(simp_Parser__need, v_ps, ":") end
            local v_body = R.call(simp_Parser__parse_block, v_ps)
            do local unused = R.call(P["push_back"], v_branches, R.list(v_cond, v_body)) end
            while R.bin("==", R.call(simp_Parser__tt, v_ps), "elif") do
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_c = R.call(simp_Parser__parse_expr, v_ps)
                do local unused = R.call(simp_Parser__need, v_ps, ":") end
                local v_b = R.call(simp_Parser__parse_block, v_ps)
                do local unused = R.call(P["push_back"], v_branches, R.list(v_c, v_b)) end
            end
            local v_else_body = R.list()
            if R.bin("==", R.call(simp_Parser__tt, v_ps), "else") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do local unused = R.call(simp_Parser__need, v_ps, ":") end
                v_else_body = R.call(simp_Parser__parse_block, v_ps)
            end
            do return R.list("if", v_branches, v_else_body) end
            do return R.None end
        end
    end
    error("no matching clause for parse_if")
end)
simp_Parser__parse_while = R.fn("parse_while", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do local unused = R.call(simp_Parser__adv, v_ps) end
            local v_cond = R.call(simp_Parser__parse_expr, v_ps)
            do local unused = R.call(simp_Parser__need, v_ps, ":") end
            local v_body = R.call(simp_Parser__parse_block, v_ps)
            do return R.list("while", v_cond, v_body) end
            do return R.None end
        end
    end
    error("no matching clause for parse_while")
end)
simp_Parser__parse_pattern_multi = R.fn("parse_pattern_multi", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_first = R.call(simp_Parser__parse_pattern, v_ps)
            if (not R.call(simp_Parser__eat, v_ps, ",")) then
                do return v_first end
            end
            local v_items = R.list(v_first)
            while true do
                do local unused = R.call(P["push_back"], v_items, R.call(simp_Parser__parse_pattern, v_ps)) end
                if (not R.call(simp_Parser__eat, v_ps, ",")) then
                    do break end
                end
            end
            do return R.list("ptuple", v_items) end
            do return R.None end
        end
    end
    error("no matching clause for parse_pattern_multi")
end)
simp_Parser__parse_for = R.fn("parse_for", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "kind"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_kind = R.patternArg(A,K,1, "kind")
            do local unused = R.call(simp_Parser__adv, v_ps) end
            local v_pat = R.call(simp_Parser__parse_pattern_multi, v_ps)
            do local unused = R.call(simp_Parser__need, v_ps, "in") end
            local v_iter = R.call(simp_Parser__parse_expr, v_ps)
            do local unused = R.call(simp_Parser__need, v_ps, ":") end
            local v_body = R.call(simp_Parser__parse_block, v_ps)
            if R.bin("==", v_kind, "efor") then
                do return R.list("for", v_pat, v_iter, v_body, true) end
            end
            do return R.list("for", v_pat, v_iter, v_body, false) end
            do return R.None end
        end
    end
    error("no matching clause for parse_for")
end)
simp_Parser__parse_map_pattern = R.fn("parse_map_pattern", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "typ"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_typ = R.patternArg(A,K,1, "typ")
            local v_map_keys = R.list()
            local v_pats = R.list()
            if (not R.call(simp_Parser__eat, v_ps, "}")) then
                while true do
                    local v_t = R.call(simp_Parser__tk, v_ps)
                    local v_kind = R.get(v_t, R.num("0"))
                    local v_text = R.get(v_t, R.num("1"))
                    if R.bin("==", v_kind, "atom") then
                        do local unused = R.call(simp_Parser__adv, v_ps) end
                        local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, R.num("2"), R.call(P["len"], v_text))
                        do local unused = R.call(P["push_back"], v_map_keys, R.list("atom", v_name)) end
                        if R.call(simp_Parser__eat, v_ps, ":") then
                            do local unused = R.call(P["push_back"], v_pats, R.call(simp_Parser__parse_pattern, v_ps)) end
                        else
                            do local unused = R.call(P["push_back"], v_pats, R.list("pvar", v_name)) end
                        end
                    elseif R.bin("==", v_kind, "str") then
                        do local unused = R.call(simp_Parser__adv, v_ps) end
                        do local unused = R.call(P["push_back"], v_map_keys, R.list("str", v_text)) end
                        do local unused = R.call(simp_Parser__need, v_ps, ":") end
                        do local unused = R.call(P["push_back"], v_pats, R.call(simp_Parser__parse_pattern, v_ps)) end
                    elseif R.bin("==", v_text, "[") then
                        do local unused = R.call(simp_Parser__adv, v_ps) end
                        local v_k = R.call(simp_Parser__parse_expr, v_ps)
                        do local unused = R.call(simp_Parser__need, v_ps, "]") end
                        do local unused = R.call(simp_Parser__need, v_ps, ":") end
                        do local unused = R.call(P["push_back"], v_map_keys, v_k) end
                        do local unused = R.call(P["push_back"], v_pats, R.call(simp_Parser__parse_pattern, v_ps)) end
                    elseif R.bin("==", v_kind, "name") then
                        do local unused = R.call(simp_Parser__adv, v_ps) end
                        do local unused = R.call(P["push_back"], v_map_keys, R.list("atom", v_text)) end
                        if R.call(simp_Parser__eat, v_ps, ":") then
                            do local unused = R.call(P["push_back"], v_pats, R.call(simp_Parser__parse_pattern, v_ps)) end
                        else
                            do local unused = R.call(P["push_back"], v_pats, R.list("pvar", v_text)) end
                        end
                    else
                        do local unused = R.call(simp_Parser__fail, R.bin("+", "bad map pattern key ", v_text)) end
                        do break end
                    end
                    if (not R.call(simp_Parser__eat, v_ps, ",")) then
                        do local unused = R.call(simp_Parser__need, v_ps, "}") end
                        do break end
                    end
                end
            end
            do return R.list("pmap", v_typ, v_map_keys, v_pats) end
            do return R.None end
        end
    end
    error("no matching clause for parse_map_pattern")
end)
simp_Parser__parse_pattern = R.fn("parse_pattern", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_t = R.call(simp_Parser__tk, v_ps)
            local v_kind = R.get(v_t, R.num("0"))
            local v_text = R.get(v_t, R.num("1"))
            if R.bin("==", v_text, "{") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do return R.call(simp_Parser__parse_map_pattern, v_ps, "") end
            end
            if ((R.bin("==", v_kind, "name") and R.bin("==", R.call(simp_Parser__next_tt, v_ps), "%")) and R.bin("==", R.get(R.call(simp_Parser__tok_at, v_ps, R.num("2")), R.num("1")), "{")) then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do return R.call(simp_Parser__parse_map_pattern, v_ps, v_text) end
            end
            if R.bin("==", v_text, "_") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do return R.list("pwild") end
            end
            if R.bin("==", v_kind, "num") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do return R.list("plit", R.list("num", v_text)) end
            end
            if (R.bin("==", v_text, "^") or R.bin("==", v_text, "$")) then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_name = R.call(simp_Parser__tt, v_ps)
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do return R.list("plit", R.list("var", v_name)) end
            end
            if R.bin("==", v_kind, "str") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                if ((R.bin("==", R.call(simp_Parser__tt, v_ps), "<>") or R.bin("==", R.call(simp_Parser__tt, v_ps), "+")) or R.bin("==", R.call(simp_Parser__tt, v_ps), "..")) then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    do return R.list("pprefix", R.list("str", v_text), R.call(simp_Parser__parse_pattern, v_ps)) end
                end
                do return R.list("plit", R.list("str", v_text)) end
            end
            if R.bin("==", v_kind, "atom") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, R.num("2"), R.call(P["len"], v_text))
                do return R.list("plit", R.list("atom", v_name)) end
            end
            if (R.bin("==", v_text, "true") or R.bin("==", v_text, "false")) then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do return R.list("plit", R.list("bool", v_text)) end
            end
            if R.bin("==", v_text, "None") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do return R.list("plit", R.list("none")) end
            end
            if R.bin("==", v_text, "[") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_items = R.list()
                local v_rest = R.list()
                if (not R.call(simp_Parser__eat, v_ps, "]")) then
                    while true do
                        do local unused = R.call(P["push_back"], v_items, R.call(simp_Parser__parse_pattern, v_ps)) end
                        if R.call(simp_Parser__eat, v_ps, "|") then
                            v_rest = R.list(R.call(simp_Parser__parse_pattern, v_ps))
                            do local unused = R.call(simp_Parser__need, v_ps, "]") end
                            do break end
                        end
                        if (not R.call(simp_Parser__eat, v_ps, ",")) then
                            do local unused = R.call(simp_Parser__need, v_ps, "]") end
                            do break end
                        end
                    end
                end
                do return R.list("plist", v_items, v_rest) end
            end
            if R.bin("==", v_text, "(") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_items = R.list()
                if (not R.call(simp_Parser__eat, v_ps, ")")) then
                    while true do
                        do local unused = R.call(P["push_back"], v_items, R.call(simp_Parser__parse_pattern, v_ps)) end
                        if (not R.call(simp_Parser__eat, v_ps, ",")) then
                            do local unused = R.call(simp_Parser__need, v_ps, ")") end
                            do break end
                        end
                    end
                end
                do return R.list("ptuple", v_items) end
            end
            if R.bin("==", v_kind, "name") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                if R.bin("==", R.call(simp_Parser__tt, v_ps), "(") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    local v_items = R.list()
                    if (not R.call(simp_Parser__eat, v_ps, ")")) then
                        while true do
                            do local unused = R.call(P["push_back"], v_items, R.call(simp_Parser__parse_pattern, v_ps)) end
                            if (not R.call(simp_Parser__eat, v_ps, ",")) then
                                do local unused = R.call(simp_Parser__need, v_ps, ")") end
                                do break end
                            end
                        end
                    end
                    do return R.list("ptag", v_text, v_items) end
                end
                do return R.list("pvar", v_text) end
            end
            do local unused = R.call(simp_Parser__fail, R.bin("+", "bad pattern token ", v_text)) end
            do return R.list("pwild") end
            do return R.None end
        end
    end
    error("no matching clause for parse_pattern")
end)
simp_Parser__read_annotation = R.fn("read_annotation", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "mode"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_mode = R.patternArg(A,K,1, "mode")
            local v_toks = R.list()
            local v_depth = R.num("0")
            while true do
                local v_t = R.call(simp_Parser__tk, v_ps)
                local v_kind = R.get(v_t, R.num("0"))
                local v_text = R.get(v_t, R.num("1"))
                if (((R.bin("==", v_kind, "eof") or R.bin("==", v_kind, "nl")) or R.bin("==", v_kind, "indent")) or R.bin("==", v_kind, "dedent")) then
                    do break end
                end
                if R.bin("==", v_depth, R.num("0")) then
                    if (R.bin("==", v_mode, "param") and ((R.bin("==", v_text, ",") or R.bin("==", v_text, ")")) or R.bin("==", v_text, "\\\\"))) then
                        do break end
                    end
                    if (R.bin("==", v_mode, "closure_param") and ((R.bin("==", v_text, ",") or R.bin("==", v_text, "|")) or R.bin("==", v_text, ")"))) then
                        do break end
                    end
                    if (R.bin("==", v_mode, "return") and (R.bin("==", v_text, "=") or R.bin("==", v_text, "when"))) then
                        do break end
                    end
                    if (R.bin("==", v_mode, "decl") and (R.bin("==", v_text, "=") or R.bin("==", v_text, ":="))) then
                        do break end
                    end
                end
                if ((R.bin("==", v_text, "(") or R.bin("==", v_text, "[")) or R.bin("==", v_text, "{")) then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                elseif ((R.bin("==", v_text, ")") or R.bin("==", v_text, "]")) or R.bin("==", v_text, "}")) then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                end
                do local unused = R.call(P["push_back"], v_toks, v_text) end
                do local unused = R.call(simp_Parser__adv, v_ps) end
            end
            do return v_toks end
            do return R.None end
        end
    end
    error("no matching clause for read_annotation")
end)
simp_Parser__parse_params = R.fn("parse_params", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "closing"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_closing = R.patternArg(A,K,1, "closing")
            do local unused = R.call(simp_Parser__need, v_ps, "(") end
            local v_params = R.list()
            local v_defaults = R.list()
            local v_shared = R.num("0")
            if (not R.call(simp_Parser__eat, v_ps, ")")) then
                while true do
                    do local unused = R.call(P["push_back"], v_params, R.call(simp_Parser__parse_pattern, v_ps)) end
                    do local unused = R.call(P["push_back"], v_defaults, R.list()) end
                    if R.call(simp_Parser__eat, v_ps, ":") then
                        local v_toks = R.call(simp_Parser__read_annotation, v_ps, "param")
                        local v_j = v_shared
                        while R.bin("<", v_j, R.call(P["len"], v_params)) do
                            R.set(v_params, v_j, R.list("pann", R.get(v_params, v_j), v_toks))
                            v_j = R.bin("+", v_j, R.num("1"))
                        end
                        v_shared = R.call(P["len"], v_params)
                    end
                    if R.call(simp_Parser__eat, v_ps, "\\\\") then
                        R.set(v_defaults, R.bin("-", R.call(P["len"], v_defaults), R.num("1")), R.list(R.call(simp_Parser__parse_expr, v_ps)))
                    end
                    if (not R.call(simp_Parser__eat, v_ps, ",")) then
                        do local unused = R.call(simp_Parser__need, v_ps, v_closing) end
                        do break end
                    end
                end
            end
            do return R.list(v_params, v_defaults) end
            do return R.None end
        end
    end
    error("no matching clause for parse_params")
end)
simp_Parser__parse_clause_generics = R.fn("parse_clause_generics", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_gens = R.list()
            while R.bin("==", R.call(simp_Parser__tt, v_ps), "'") do
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_name = R.call(simp_Parser__tt, v_ps)
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do local unused = R.call(P["push_back"], v_gens, R.bin("+", "'", v_name)) end
            end
            do return v_gens end
            do return R.None end
        end
    end
    error("no matching clause for parse_clause_generics")
end)
simp_Parser__parse_function = R.fn("parse_function", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do local unused = R.call(simp_Parser__adv, v_ps) end
            local v_name = R.call(simp_Parser__tt, v_ps)
            do local unused = R.call(simp_Parser__adv, v_ps) end
            local v_clauses = R.list()
            while true do
                local v_gens = R.call(simp_Parser__parse_clause_generics, v_ps)
                if R.bin("!=", R.call(simp_Parser__tt, v_ps), "(") then
                    do local unused = R.call(simp_Parser__fail, "expected function parameters") end
                    do break end
                end
                local v_parsed = R.call(simp_Parser__parse_params, v_ps, ")")
                local v_params = R.get(v_parsed, R.num("0"))
                local v_defaults = R.get(v_parsed, R.num("1"))
                local v_result_tokens = R.list()
                if R.call(simp_Parser__eat, v_ps, ":") then
                    v_result_tokens = R.call(simp_Parser__read_annotation, v_ps, "return")
                end
                local v_guard = R.list()
                if R.call(simp_Parser__eat, v_ps, "when") then
                    v_guard = R.list(R.call(simp_Parser__parse_expr, v_ps))
                end
                do local unused = R.call(simp_Parser__need, v_ps, "=") end
                local v_body = R.call(simp_Parser__parse_block, v_ps)
                do local unused = R.call(P["push_back"], v_clauses, R.list(v_params, v_defaults, v_guard, v_body, v_result_tokens, v_gens)) end
                if (R.bin("==", R.call(simp_Parser__tt, v_ps), "fun") and R.bin("==", R.call(simp_Parser__next_tt, v_ps), v_name)) then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                else
                    do break end
                end
            end
            do return R.list("fun", v_name, v_clauses) end
            do return R.None end
        end
    end
    error("no matching clause for parse_function")
end)
simp_Parser__parse_typedef = R.fn("parse_typedef", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do local unused = R.call(simp_Parser__adv, v_ps) end
            local v_name = R.call(simp_Parser__tt, v_ps)
            do local unused = R.call(simp_Parser__adv, v_ps) end
            local v_params = R.list()
            while R.bin("==", R.call(simp_Parser__tt, v_ps), "'") do
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do local unused = R.call(P["push_back"], v_params, R.bin("+", "'", R.call(simp_Parser__tt, v_ps))) end
                do local unused = R.call(simp_Parser__adv, v_ps) end
            end
            do local unused = R.call(simp_Parser__need, v_ps, "=") end
            local v_toks = R.call(simp_Parser__read_annotation, v_ps, "typedef")
            do local unused = R.call(simp_Parser__end_statement, v_ps) end
            do return R.list("typedef", v_name, v_params, v_toks) end
            do return R.None end
        end
    end
    error("no matching clause for parse_typedef")
end)
simp_Parser__parse_use = R.fn("parse_use", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do local unused = R.call(simp_Parser__adv, v_ps) end
            local v_root = R.call(simp_Parser__tt, v_ps)
            do local unused = R.call(simp_Parser__adv, v_ps) end
            local v_mode = "module"
            local v_parts = R.list()
            if R.bin("==", R.call(simp_Parser__tt, v_ps), "...") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                v_mode = "all"
            elseif R.call(simp_Parser__eat, v_ps, ".") then
                if R.bin("==", R.call(simp_Parser__tt, v_ps), "...") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    v_mode = "all"
                elseif R.call(simp_Parser__eat, v_ps, "{") then
                    v_mode = "group"
                    if (not R.call(simp_Parser__eat, v_ps, "}")) then
                        while true do
                            do local unused = R.call(P["push_back"], v_parts, R.call(simp_Parser__tt, v_ps)) end
                            do local unused = R.call(simp_Parser__adv, v_ps) end
                            if (not R.call(simp_Parser__eat, v_ps, ",")) then
                                do local unused = R.call(simp_Parser__need, v_ps, "}") end
                                do break end
                            end
                        end
                    end
                else
                    v_mode = "member"
                    do local unused = R.call(P["push_back"], v_parts, R.call(simp_Parser__tt, v_ps)) end
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                end
            end
            do local unused = R.call(simp_Parser__end_statement, v_ps) end
            do return R.list("use", v_root, v_mode, v_parts) end
            do return R.None end
        end
    end
    error("no matching clause for parse_use")
end)
simp_Parser__label_active = R.fn("label_active", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "name"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_name = R.patternArg(A,K,1, "name")
            if R.bin("<", R.call(P["len"], v_ps), R.num("4")) then
                do return false end
            end
            for _item in R.iter(R.get(v_ps, R.num("3"))) do
                local v_label = _item
                if R.bin("==", v_label, v_name) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for label_active")
end)
simp_Parser__scan_top_assign = R.fn("scan_top_assign", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "want"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_want = R.patternArg(A,K,1, "want")
            local v_toks = R.get(v_ps, R.num("0"))
            local v_i = R.get(v_ps, R.num("1"))
            local v_depth = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_toks)) do
                local v_t = R.get(v_toks, v_i)
                local v_kind = R.get(v_t, R.num("0"))
                local v_text = R.get(v_t, R.num("1"))
                if (((R.bin("==", v_kind, "nl") or R.bin("==", v_kind, "eof")) or R.bin("==", v_kind, "indent")) or R.bin("==", v_kind, "dedent")) then
                    do return false end
                end
                if (R.bin("==", v_depth, R.num("0")) and R.bin("==", v_text, v_want)) then
                    do return true end
                end
                if ((R.bin("==", v_text, "(") or R.bin("==", v_text, "[")) or R.bin("==", v_text, "{")) then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                elseif ((R.bin("==", v_text, ")") or R.bin("==", v_text, "]")) or R.bin("==", v_text, "}")) then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for scan_top_assign")
end)
simp_Parser__parse_statement = R.fn("parse_statement", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_t = R.call(simp_Parser__tk, v_ps)
            local v_text = R.get(v_t, R.num("1"))
            if R.bin("==", v_text, "use") then
                do return R.call(simp_Parser__parse_use, v_ps) end
            end
            if R.bin("==", v_text, "typedef") then
                do return R.call(simp_Parser__parse_typedef, v_ps) end
            end
            if R.bin("==", v_text, "fun") then
                do return R.call(simp_Parser__parse_function, v_ps) end
            end
            if (((R.bin("==", R.get(v_t, R.num("0")), "name") or R.bin("==", v_text, "block")) and R.bin("==", R.call(simp_Parser__next_tt, v_ps), ":")) and R.bin("==", R.get(R.call(simp_Parser__tok_at, v_ps, R.num("2")), R.num("0")), "nl")) then
                local v_label = v_text
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do local unused = R.call(simp_Parser__adv, v_ps) end
                if R.bin("<", R.call(P["len"], v_ps), R.num("4")) then
                    do local unused = R.call(P["push_back"], v_ps, R.list()) end
                end
                do local unused = R.call(P["push_back"], R.get(v_ps, R.num("3")), v_label) end
                local v_body = R.call(simp_Parser__parse_block, v_ps)
                do local unused = R.call(P["remove"], R.get(v_ps, R.num("3")), R.bin("-", R.call(P["len"], R.get(v_ps, R.num("3"))), R.num("1"))) end
                do return R.list("labeled", v_label, v_body) end
            end
            if R.bin("==", v_text, "if") then
                do return R.call(simp_Parser__parse_if, v_ps) end
            end
            if R.bin("==", v_text, "while") then
                do return R.call(simp_Parser__parse_while, v_ps) end
            end
            if (R.bin("==", v_text, "for") or R.bin("==", v_text, "efor")) then
                do return R.call(simp_Parser__parse_for, v_ps, v_text) end
            end
            if R.bin("==", v_text, "return") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                if R.bin("==", R.call(simp_Parser__tk_kind, v_ps), "nl") then
                    do local unused = R.call(simp_Parser__need_kind, v_ps, "nl") end
                    do return R.list("return", R.list("none")) end
                end
                local v_e = R.call(simp_Parser__parse_expr, v_ps)
                do local unused = R.call(simp_Parser__end_statement, v_ps) end
                do return R.list("return", v_e) end
            end
            if R.bin("==", v_text, "break") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                if R.bin("==", R.call(simp_Parser__tk_kind, v_ps), "nl") then
                    do local unused = R.call(simp_Parser__need_kind, v_ps, "nl") end
                    do return R.list("break") end
                end
                local v_nxt = R.call(simp_Parser__tk, v_ps)
                if ((R.bin("==", R.get(v_nxt, R.num("0")), "name") and R.bin("==", R.get(R.call(simp_Parser__tok_at, v_ps, R.num("1")), R.num("0")), "nl")) and R.call(simp_Parser__label_active, v_ps, R.get(v_nxt, R.num("1")))) then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    do local unused = R.call(simp_Parser__end_statement, v_ps) end
                    do return R.list("break_label", R.get(v_nxt, R.num("1"))) end
                end
                local v_e = R.call(simp_Parser__parse_expr, v_ps)
                do local unused = R.call(simp_Parser__end_statement, v_ps) end
                do return R.list("break_value", v_e) end
            end
            if (R.bin("==", R.get(v_t, R.num("0")), "name") and R.bin("==", R.call(simp_Parser__next_tt, v_ps), ":=")) then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_e = R.call(simp_Parser__parse_expr, v_ps)
                do local unused = R.call(simp_Parser__end_statement, v_ps) end
                do return R.list("decl", v_text, v_e) end
            end
            if (R.bin("==", R.get(v_t, R.num("0")), "name") and R.bin("==", R.call(simp_Parser__next_tt, v_ps), ":")) then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_toks = R.call(simp_Parser__read_annotation, v_ps, "decl")
                if R.bin("==", R.call(P["len"], v_toks), R.num("0")) then
                    do local unused = R.call(simp_Parser__fail, "empty type annotation") end
                end
                if ((not R.call(simp_Parser__eat, v_ps, "=")) and (not R.call(simp_Parser__eat, v_ps, ":="))) then
                    do local unused = R.call(simp_Parser__fail, "expected = after type annotation") end
                end
                local v_e = R.call(simp_Parser__parse_expr, v_ps)
                if ((R.bin(">", R.call(P["len"], v_toks), R.num("0")) and R.bin("==", R.get(v_e, R.num("0")), "maplit")) and R.bin("==", R.get(v_e, R.num("1")), "")) then
                    R.set(v_e, R.num("1"), R.get(v_toks, R.num("0")))
                end
                do local unused = R.call(simp_Parser__end_statement, v_ps) end
                do return R.list("decl_typed", v_text, v_toks, v_e) end
            end
            if R.call(simp_Parser__scan_top_assign, v_ps, ":=") then
                local v_pat = R.call(simp_Parser__parse_pattern_multi, v_ps)
                do local unused = R.call(simp_Parser__need, v_ps, ":=") end
                local v_e = R.call(simp_Parser__parse_expr, v_ps)
                do local unused = R.call(simp_Parser__end_statement, v_ps) end
                do return R.list("destructure", v_pat, v_e) end
            end
            local v_e = R.call(simp_Parser__parse_expr, v_ps)
            if R.bin("==", R.call(simp_Parser__tt, v_ps), "=") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_val = R.call(simp_Parser__parse_expr, v_ps)
                do local unused = R.call(simp_Parser__end_statement, v_ps) end
                do return R.list("assign", v_e, v_val) end
            end
            do local unused = R.call(simp_Parser__end_statement, v_ps) end
            do return R.list("expr", v_e) end
            do return R.None end
        end
    end
    error("no matching clause for parse_statement")
end)
simp_Parser__parse_expr = R.fn("parse_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do return R.call(simp_Parser__parse_binary, v_ps, R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for parse_expr")
end)
simp_Parser__parse_binary = R.fn("parse_binary", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "minp"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_minp = R.patternArg(A,K,1, "minp")
            local v_left = R.call(simp_Parser__parse_unary, v_ps)
            while true do
                local v_oper = R.call(simp_Parser__tt, v_ps)
                local v_p = R.call(simp_Parser__prec, v_oper)
                if (R.bin("==", v_p, R.num("0")) or R.bin("<", v_p, v_minp)) then
                    do break end
                end
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_right = R.call(simp_Parser__parse_binary, v_ps, R.bin("+", v_p, R.num("1")))
                v_left = R.list("binary", v_oper, v_left, v_right)
            end
            do return v_left end
            do return R.None end
        end
    end
    error("no matching clause for parse_binary")
end)
simp_Parser__parse_unary = R.fn("parse_unary", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_t = R.call(simp_Parser__tt, v_ps)
            if ((R.bin("==", v_t, "-") or R.bin("==", v_t, "not")) or R.bin("==", v_t, "!")) then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do return R.list("unary", v_t, R.call(simp_Parser__parse_unary, v_ps)) end
            end
            do return R.call(simp_Parser__parse_postfix, v_ps) end
            do return R.None end
        end
    end
    error("no matching clause for parse_unary")
end)
simp_Parser__parse_postfix = R.fn("parse_postfix", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_e = R.call(simp_Parser__parse_primary, v_ps)
            while true do
                if R.bin("==", R.call(simp_Parser__tt, v_ps), "(") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    local v_args = R.list()
                    if (not R.call(simp_Parser__eat, v_ps, ")")) then
                        while true do
                            do local unused = R.call(P["push_back"], v_args, R.call(simp_Parser__parse_expr, v_ps)) end
                            if (not R.call(simp_Parser__eat, v_ps, ",")) then
                                do local unused = R.call(simp_Parser__need, v_ps, ")") end
                                do break end
                            end
                        end
                    end
                    v_e = R.list("call", v_e, v_args)
                elseif R.bin("==", R.call(simp_Parser__tt, v_ps), ".") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    local v_name = R.call(simp_Parser__tt, v_ps)
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    v_e = R.list("field", v_e, v_name)
                elseif R.bin("==", R.call(simp_Parser__tt, v_ps), "[") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    local v_key = R.call(simp_Parser__parse_expr, v_ps)
                    do local unused = R.call(simp_Parser__need, v_ps, "]") end
                    v_e = R.list("index", v_e, v_key)
                elseif R.bin("==", R.call(simp_Parser__tt, v_ps), "?") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    v_e = R.list("propagate", v_e)
                else
                    do break end
                end
            end
            do return v_e end
            do return R.None end
        end
    end
    error("no matching clause for parse_postfix")
end)
simp_Parser__parse_map_entries = R.fn("parse_map_entries", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "map_keys", "vals"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_map_keys = R.patternArg(A,K,1, "map_keys")
            local v_vals = R.patternArg(A,K,2, "vals")
            while (not R.call(simp_Parser__eat, v_ps, "}")) do
                local v_t = R.call(simp_Parser__tk, v_ps)
                local v_kind = R.get(v_t, R.num("0"))
                local v_text = R.get(v_t, R.num("1"))
                if R.bin("==", v_kind, "atom") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, R.num("2"), R.call(P["len"], v_text))
                    do local unused = R.call(P["push_back"], v_map_keys, R.list("atom", v_name)) end
                    if R.call(simp_Parser__eat, v_ps, ":") then
                        do local unused = R.call(P["push_back"], v_vals, R.call(simp_Parser__parse_expr, v_ps)) end
                    else
                        do local unused = R.call(P["push_back"], v_vals, R.list("var", v_name)) end
                    end
                elseif R.bin("==", v_kind, "str") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    do local unused = R.call(P["push_back"], v_map_keys, R.list("str", v_text)) end
                    do local unused = R.call(simp_Parser__need, v_ps, ":") end
                    do local unused = R.call(P["push_back"], v_vals, R.call(simp_Parser__parse_expr, v_ps)) end
                elseif R.bin("==", v_text, "[") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    local v_k = R.call(simp_Parser__parse_expr, v_ps)
                    do local unused = R.call(simp_Parser__need, v_ps, "]") end
                    do local unused = R.call(simp_Parser__need, v_ps, ":") end
                    do local unused = R.call(P["push_back"], v_map_keys, v_k) end
                    do local unused = R.call(P["push_back"], v_vals, R.call(simp_Parser__parse_expr, v_ps)) end
                elseif R.bin("==", v_kind, "name") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    do local unused = R.call(P["push_back"], v_map_keys, R.list("atom", v_text)) end
                    do local unused = R.call(simp_Parser__need, v_ps, ":") end
                    do local unused = R.call(P["push_back"], v_vals, R.call(simp_Parser__parse_expr, v_ps)) end
                else
                    do local unused = R.call(simp_Parser__fail, R.bin("+", "bad map key ", v_text)) end
                    do break end
                end
                if (not R.call(simp_Parser__eat, v_ps, ",")) then
                    do local unused = R.call(simp_Parser__need, v_ps, "}") end
                    do break end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for parse_map_entries")
end)
simp_Parser__parse_branch_body = R.fn("parse_branch_body", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if R.bin("==", R.call(simp_Parser__tk_kind, v_ps), "nl") then
                do return R.list(R.call(simp_Parser__parse_block, v_ps), true) end
            end
            local v_e = R.call(simp_Parser__parse_expr, v_ps)
            do return R.list(R.list(R.list("expr", v_e)), false) end
            do return R.None end
        end
    end
    error("no matching clause for parse_branch_body")
end)
simp_Parser__parse_if_expr = R.fn("parse_if_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do local unused = R.call(simp_Parser__adv, v_ps) end
            local v_branches = R.list()
            local v_cond = R.call(simp_Parser__parse_expr, v_ps)
            do local unused = R.call(simp_Parser__need, v_ps, ":") end
            local v_br = R.call(simp_Parser__parse_branch_body, v_ps)
            do local unused = R.call(P["push_back"], v_branches, R.list(v_cond, R.get(v_br, R.num("0")))) end
            local v_last_block = R.get(v_br, R.num("1"))
            while R.bin("==", R.call(simp_Parser__tt, v_ps), "elif") do
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_c = R.call(simp_Parser__parse_expr, v_ps)
                do local unused = R.call(simp_Parser__need, v_ps, ":") end
                local v_b = R.call(simp_Parser__parse_branch_body, v_ps)
                do local unused = R.call(P["push_back"], v_branches, R.list(v_c, R.get(v_b, R.num("0")))) end
                v_last_block = R.get(v_b, R.num("1"))
            end
            local v_else_body = R.list()
            if R.bin("==", R.call(simp_Parser__tt, v_ps), "else") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do local unused = R.call(simp_Parser__need, v_ps, ":") end
                local v_b = R.call(simp_Parser__parse_branch_body, v_ps)
                v_else_body = R.get(v_b, R.num("0"))
                v_last_block = R.get(v_b, R.num("1"))
            end
            if v_last_block then
                R.set(v_ps, R.num("2"), true)
            end
            do return R.list("ifexpr", v_branches, v_else_body) end
            do return R.None end
        end
    end
    error("no matching clause for parse_if_expr")
end)
simp_Parser__parse_match_expr = R.fn("parse_match_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do local unused = R.call(simp_Parser__adv, v_ps) end
            local v_subjects = R.list(R.call(simp_Parser__parse_expr, v_ps))
            while R.call(simp_Parser__eat, v_ps, ",") do
                do local unused = R.call(P["push_back"], v_subjects, R.call(simp_Parser__parse_expr, v_ps)) end
            end
            do local unused = R.call(simp_Parser__need, v_ps, ":") end
            do local unused = R.call(simp_Parser__need_kind, v_ps, "nl") end
            do local unused = R.call(simp_Parser__need_kind, v_ps, "indent") end
            local v_arms = R.list()
            while (R.bin("!=", R.call(simp_Parser__tk_kind, v_ps), "dedent") and R.bin("!=", R.call(simp_Parser__tk_kind, v_ps), "eof")) do
                if R.bin("==", R.call(simp_Parser__tk_kind, v_ps), "nl") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                else
                    local v_pat = R.call(simp_Parser__parse_pattern_multi, v_ps)
                    local v_guard = R.list()
                    if R.call(simp_Parser__eat, v_ps, "when") then
                        v_guard = R.list(R.call(simp_Parser__parse_expr, v_ps))
                    end
                    do local unused = R.call(simp_Parser__need, v_ps, "=>") end
                    local v_body = R.list()
                    if R.bin("==", R.call(simp_Parser__tk_kind, v_ps), "nl") then
                        v_body = R.call(simp_Parser__parse_block, v_ps)
                    elseif (R.bin("==", R.call(simp_Parser__tt, v_ps), "_") and R.bin("==", R.call(simp_Parser__next_tt, v_ps), "")) then
                        do local unused = R.call(simp_Parser__adv, v_ps) end
                        do local unused = R.call(simp_Parser__need_kind, v_ps, "nl") end
                    else
                        local v_e = R.call(simp_Parser__parse_expr, v_ps)
                        v_body = R.list(R.list("expr", v_e))
                        do local unused = R.call(simp_Parser__end_statement, v_ps) end
                    end
                    do local unused = R.call(P["push_back"], v_arms, R.list(v_pat, v_guard, v_body)) end
                end
            end
            do local unused = R.call(simp_Parser__need_kind, v_ps, "dedent") end
            R.set(v_ps, R.num("2"), true)
            do return R.list("matchexpr", v_subjects, v_arms) end
            do return R.None end
        end
    end
    error("no matching clause for parse_match_expr")
end)
simp_Parser__parse_loop_expr = R.fn("parse_loop_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "kind"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_kind = R.patternArg(A,K,1, "kind")
            do local unused = R.call(simp_Parser__adv, v_ps) end
            if R.bin("==", v_kind, "while") then
                local v_cond = R.call(simp_Parser__parse_expr, v_ps)
                do local unused = R.call(simp_Parser__need, v_ps, ":") end
                local v_body = R.call(simp_Parser__parse_block, v_ps)
                R.set(v_ps, R.num("2"), true)
                do return R.list("loopexpr", "while", v_cond, R.list(), R.list(), v_body) end
            end
            if (R.bin("==", v_kind, "for") or R.bin("==", v_kind, "efor")) then
                local v_pat = R.call(simp_Parser__parse_pattern_multi, v_ps)
                do local unused = R.call(simp_Parser__need, v_ps, "in") end
                local v_iter = R.call(simp_Parser__parse_expr, v_ps)
                do local unused = R.call(simp_Parser__need, v_ps, ":") end
                local v_body = R.call(simp_Parser__parse_block, v_ps)
                R.set(v_ps, R.num("2"), true)
                do return R.list("loopexpr", v_kind, R.list("none"), v_pat, v_iter, v_body) end
            end
            do local unused = R.call(simp_Parser__need, v_ps, ":") end
            local v_body = R.call(simp_Parser__parse_block, v_ps)
            R.set(v_ps, R.num("2"), true)
            do return R.list("loopexpr", "loop", R.list("none"), R.list(), R.list(), v_body) end
            do return R.None end
        end
    end
    error("no matching clause for parse_loop_expr")
end)
simp_Parser__parse_closure_body = R.fn("parse_closure_body", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_body = R.list()
            if R.call(simp_Parser__eat, v_ps, "}") then
                do return v_body end
            end
            while true do
                local v_t = R.call(simp_Parser__tk, v_ps)
                local v_text = R.get(v_t, R.num("1"))
                if R.bin("==", v_text, "return") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    if (R.bin("==", R.call(simp_Parser__tt, v_ps), "}") or R.bin("==", R.call(simp_Parser__tt, v_ps), ";")) then
                        do local unused = R.call(P["push_back"], v_body, R.list("return", R.list("none"))) end
                    else
                        do local unused = R.call(P["push_back"], v_body, R.list("return", R.call(simp_Parser__parse_expr, v_ps))) end
                    end
                elseif R.bin("==", v_text, "break") then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    if (R.bin("==", R.call(simp_Parser__tt, v_ps), "}") or R.bin("==", R.call(simp_Parser__tt, v_ps), ";")) then
                        do local unused = R.call(P["push_back"], v_body, R.list("break")) end
                    else
                        do local unused = R.call(P["push_back"], v_body, R.list("break_value", R.call(simp_Parser__parse_expr, v_ps))) end
                    end
                elseif (R.bin("==", R.get(v_t, R.num("0")), "name") and R.bin("==", R.call(simp_Parser__next_tt, v_ps), ":=")) then
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    do local unused = R.call(simp_Parser__adv, v_ps) end
                    do local unused = R.call(P["push_back"], v_body, R.list("decl", v_text, R.call(simp_Parser__parse_expr, v_ps))) end
                else
                    local v_e = R.call(simp_Parser__parse_expr, v_ps)
                    if R.bin("==", R.call(simp_Parser__tt, v_ps), "=") then
                        do local unused = R.call(simp_Parser__adv, v_ps) end
                        do local unused = R.call(P["push_back"], v_body, R.list("assign", v_e, R.call(simp_Parser__parse_expr, v_ps))) end
                    else
                        do local unused = R.call(P["push_back"], v_body, R.list("expr", v_e)) end
                    end
                end
                if R.call(simp_Parser__eat, v_ps, "}") then
                    do break end
                end
                do local unused = R.call(simp_Parser__need, v_ps, ";") end
                if R.call(simp_Parser__eat, v_ps, "}") then
                    do break end
                end
            end
            do return v_body end
            do return R.None end
        end
    end
    error("no matching clause for parse_closure_body")
end)
simp_Parser__parse_primary = R.fn("parse_primary", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_t = R.call(simp_Parser__tk, v_ps)
            local v_kind = R.get(v_t, R.num("0"))
            local v_text = R.get(v_t, R.num("1"))
            if R.bin("==", v_text, "if") then
                do return R.call(simp_Parser__parse_if_expr, v_ps) end
            end
            if R.bin("==", v_text, "match") then
                do return R.call(simp_Parser__parse_match_expr, v_ps) end
            end
            if (((R.bin("==", v_text, "loop") or R.bin("==", v_text, "while")) or R.bin("==", v_text, "for")) or R.bin("==", v_text, "efor")) then
                do return R.call(simp_Parser__parse_loop_expr, v_ps, v_text) end
            end
            if R.bin("==", v_text, "{") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_map_keys = R.list()
                local v_vals = R.list()
                do local unused = R.call(simp_Parser__parse_map_entries, v_ps, v_map_keys, v_vals) end
                do return R.list("maplit", "", v_map_keys, v_vals) end
            end
            if ((R.bin("==", v_kind, "name") and R.bin("==", R.call(simp_Parser__next_tt, v_ps), "%")) and R.bin("==", R.get(R.call(simp_Parser__tok_at, v_ps, R.num("2")), R.num("1")), "{")) then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do local unused = R.call(simp_Parser__adv, v_ps) end
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_map_keys = R.list()
                local v_vals = R.list()
                do local unused = R.call(simp_Parser__parse_map_entries, v_ps, v_map_keys, v_vals) end
                do return R.list("maplit", v_text, v_map_keys, v_vals) end
            end
            if R.bin("==", v_text, "(") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                if R.call(simp_Parser__eat, v_ps, ")") then
                    do return R.list("tuple", R.list()) end
                end
                local v_first = R.call(simp_Parser__parse_expr, v_ps)
                if R.call(simp_Parser__eat, v_ps, ")") then
                    do return v_first end
                end
                do local unused = R.call(simp_Parser__need, v_ps, ",") end
                local v_items = R.list(v_first)
                if (not R.call(simp_Parser__eat, v_ps, ")")) then
                    while true do
                        do local unused = R.call(P["push_back"], v_items, R.call(simp_Parser__parse_expr, v_ps)) end
                        if (not R.call(simp_Parser__eat, v_ps, ",")) then
                            do local unused = R.call(simp_Parser__need, v_ps, ")") end
                            do break end
                        end
                    end
                end
                do return R.list("tuple", v_items) end
            end
            if R.bin("==", v_text, "[") then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_items = R.list()
                if (not R.call(simp_Parser__eat, v_ps, "]")) then
                    while true do
                        do local unused = R.call(P["push_back"], v_items, R.call(simp_Parser__parse_expr, v_ps)) end
                        if (not R.call(simp_Parser__eat, v_ps, ",")) then
                            do local unused = R.call(simp_Parser__need, v_ps, "]") end
                            do break end
                        end
                    end
                end
                do return R.list("list", v_items) end
            end
            if (R.bin("==", v_text, "|") or R.bin("==", v_text, "||")) then
                do local unused = R.call(simp_Parser__adv, v_ps) end
                local v_params = R.list()
                if (R.bin("==", v_text, "|") and (not R.call(simp_Parser__eat, v_ps, "|"))) then
                    while true do
                        do local unused = R.call(P["push_back"], v_params, R.call(simp_Parser__parse_pattern, v_ps)) end
                        if R.call(simp_Parser__eat, v_ps, ":") then
                            while ((R.bin("!=", R.call(simp_Parser__tt, v_ps), ",") and R.bin("!=", R.call(simp_Parser__tt, v_ps), "|")) and R.bin("!=", R.call(simp_Parser__tt, v_ps), "")) do
                                do local unused = R.call(simp_Parser__adv, v_ps) end
                            end
                        end
                        if (not R.call(simp_Parser__eat, v_ps, ",")) then
                            do local unused = R.call(simp_Parser__need, v_ps, "|") end
                            do break end
                        end
                    end
                end
                do local unused = R.call(simp_Parser__need, v_ps, "{") end
                local v_body = R.call(simp_Parser__parse_closure_body, v_ps)
                do return R.list("closure", v_params, v_body) end
            end
            do local unused = R.call(simp_Parser__adv, v_ps) end
            if R.bin("==", v_kind, "num") then
                do return R.list("num", v_text) end
            end
            if R.bin("==", v_kind, "str") then
                do return R.list("str", v_text) end
            end
            if (R.bin("==", v_text, "true") or R.bin("==", v_text, "false")) then
                do return R.list("bool", v_text) end
            end
            if R.bin("==", v_text, "None") then
                do return R.list("none") end
            end
            if R.bin("==", v_kind, "atom") then
                local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, R.num("2"), R.call(P["len"], v_text))
                do return R.list("atom", v_name) end
            end
            if R.bin("==", v_kind, "name") then
                do return R.list("var", v_text) end
            end
            do local unused = R.call(simp_Parser__fail, R.bin("+", "unexpected token ", v_text)) end
            do return R.list("none") end
            do return R.None end
        end
    end
    error("no matching clause for parse_primary")
end)
simp_Modules__module_loaded = R.fn("module_loaded", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "ctx"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            for _item in R.iter(R.get(v_ctx, R.num("3"))) do
                local v_unit = _item
                if R.bin("==", R.get(v_unit, R.num("0")), v_root) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for module_loaded")
end)
simp_Modules__module_function_names = R.fn("module_function_names", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "ctx"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            for _item in R.iter(R.get(v_ctx, R.num("2"))) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_root) then
                    do return R.get(v_pair, R.num("1")) end
                end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for module_function_names")
end)
simp_Modules__add_import = R.fn("add_import", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "member", "ctx"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_member = R.patternArg(A,K,1, "member")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            local v_fnames = R.call(simp_Modules__module_function_names, v_root, v_ctx)
            if (not R.call(simp_Codegen__in_list, v_fnames, v_member)) then
                do local unused = R.call(simp_Parser__fail, R.bin("+", R.bin("+", R.bin("+", "unknown module member ", v_root), "."), v_member)) end
            end
            do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("1")), R.list(v_member, R.bin("+", R.bin("+", R.bin("+", "simp_", v_root), "__"), v_member))) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for add_import")
end)
simp_Modules__load_module = R.fn("load_module", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "dir", "ctx"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_dir = R.patternArg(A,K,1, "dir")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            if R.call(simp_Modules__module_loaded, v_root, v_ctx) then
                do return R.None end
            end
            local v_path = R.bin("+", R.bin("+", R.bin("+", v_dir, "/"), v_root), ".simp")
            local v_src = R.call(P["unwrap"], R.call(P["read_file"], v_path))
            local v_toks = R.call(simp_Lexer__lex, v_src)
            local v_ps = R.list(v_toks, R.num("0"), false, R.list())
            local v_mstmts = R.call(simp_Parser__parse_program, v_ps)
            local v_fnames = R.list()
            for _item in R.iter(v_mstmts) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "fun") then
                    do local unused = R.call(P["push_back"], v_fnames, R.get(v_st, R.num("1"))) end
                end
            end
            do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("3")), R.list(v_root, v_mstmts)) end
            do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("2")), R.list(v_root, v_fnames)) end
            do local unused = R.call(simp_Modules__resolve_uses, v_mstmts, v_dir, v_ctx) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for load_module")
end)
simp_Modules__resolve_uses = R.fn("resolve_uses", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "dir", "ctx"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_dir = R.patternArg(A,K,1, "dir")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "use") then
                    local v_root = R.get(v_st, R.num("1"))
                    local v_mode = R.get(v_st, R.num("2"))
                    local v_parts = R.get(v_st, R.num("3"))
                    do local unused = R.call(simp_Modules__load_module, v_root, v_dir, v_ctx) end
                    if R.bin("==", v_mode, "all") then
                        local v_fnames = R.call(simp_Modules__module_function_names, v_root, v_ctx)
                        for _item in R.iter(v_fnames) do
                            local v_fname = _item
                            do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("1")), R.list(v_fname, R.bin("+", R.bin("+", R.bin("+", "simp_", v_root), "__"), v_fname))) end
                        end
                    elseif (R.bin("==", v_mode, "group") or R.bin("==", v_mode, "member")) then
                        for _item in R.iter(v_parts) do
                            local v_part = _item
                            do local unused = R.call(simp_Modules__add_import, v_root, v_part, v_ctx) end
                        end
                    end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for resolve_uses")
end)
simp_Codegen__builtin_list = R.fn("builtin_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            do return R.list("Lua", "print", "str", "Some", "Ok", "Err", "filter", "map", "transform", "size", "len", "empty", "all", "any", "for_each", "sum", "reduce", "fold", "collect", "enumerate", "range", "zip", "keys", "values", "at", "front", "back", "capacity", "reserve", "shrink_to_fit", "insert", "push_back", "push_front", "push", "append", "emplace_back", "remove", "pop_back", "pop_front", "pop", "erase", "clear", "resize", "extend", "assign", "slice", "swap", "reverse", "sort", "sorted", "find_if", "find", "contains", "count", "split", "join", "lower", "upper", "trim", "trim_start", "trim_end", "starts_with", "ends_with", "replace", "utf8_len", "utf8_chars", "utf8_slice", "is_some", "is_none", "is_ok", "is_err", "ok", "err", "unwrap", "unwrap_err", "expect", "expect_err", "unwrap_or", "unwrap_or_else", "map_err", "and_then", "or_else", "or", "ok_or", "ok_or_else", "is_some_and", "is_ok_and", "inspect", "map_or", "map_or_else", "flatten", "flat_map", "filter_map", "partition", "group_by", "unique", "take", "skip", "take_while", "skip_while", "min_by", "max_by", "sort_by", "index_of", "sum_by", "entries", "has_key", "get_or", "merge", "map_values", "put", "update", "abs", "min", "max", "clamp", "floor", "ceil", "round", "gcd", "divmod", "parse_int", "parse_decimal", "sqrt", "pow", "random", "random_int", "random_seed", "cli_args", "env", "read_file", "write_file", "read_stdin", "exit", "path_join", "path_dirname", "path_basename", "path_ext") end
            do return R.None end
        end
    end
    error("no matching clause for builtin_list")
end)
simp_Codegen__in_list = R.fn("in_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "want"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_want = R.patternArg(A,K,1, "want")
            for _item in R.iter(v_items) do
                local v_item = _item
                if R.bin("==", v_item, v_want) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for in_list")
end)
simp_Codegen__is_builtin = R.fn("is_builtin", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return R.call(simp_Codegen__in_list, R.call(simp_Codegen__builtin_list), v_name) end
            do return R.None end
        end
    end
    error("no matching clause for is_builtin")
end)
simp_Codegen__builtin_ref = R.fn("builtin_ref", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            if (((((R.bin("==", v_name, "Lua") or R.bin("==", v_name, "print")) or R.bin("==", v_name, "str")) or R.bin("==", v_name, "Some")) or R.bin("==", v_name, "Ok")) or R.bin("==", v_name, "Err")) then
                do return R.bin("+", R.bin("+", "R[", R.call(simp_Codegen__lua_quote, v_name)), "]") end
            end
            do return R.bin("+", R.bin("+", "P[", R.call(simp_Codegen__lua_quote, v_name)), "]") end
            do return R.None end
        end
    end
    error("no matching clause for builtin_ref")
end)
simp_Codegen__is_user_fn = R.fn("is_user_fn", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name", "ctx"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            do return R.call(simp_Codegen__in_list, R.get(v_ctx, R.num("0")), v_name) end
            do return R.None end
        end
    end
    error("no matching clause for is_user_fn")
end)
simp_Codegen__add_local_name = R.fn("add_local_name", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"out", "name"},false,false) then
            local v_out = R.patternArg(A,K,0, "out")
            local v_name = R.patternArg(A,K,1, "name")
            if (not R.call(simp_Codegen__in_list, v_out, v_name)) then
                do local unused = R.call(P["push_back"], v_out, v_name) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for add_local_name")
end)
simp_Codegen__collect_pat_locals = R.fn("collect_pat_locals", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pat", "out"},false,false) then
            local v_pat = R.patternArg(A,K,0, "pat")
            local v_out = R.patternArg(A,K,1, "out")
            local v_tag = R.get(v_pat, R.num("0"))
            if R.bin("==", v_tag, "pann") then
                do local unused = R.call(simp_Codegen__collect_pat_locals, R.get(v_pat, R.num("1")), v_out) end
            elseif R.bin("==", v_tag, "pvar") then
                do local unused = R.call(simp_Codegen__add_local_name, v_out, R.get(v_pat, R.num("1"))) end
            elseif R.bin("==", v_tag, "plist") then
                for _item in R.iter(R.get(v_pat, R.num("1"))) do
                    local v_item = _item
                    do local unused = R.call(simp_Codegen__collect_pat_locals, v_item, v_out) end
                end
                for _item in R.iter(R.get(v_pat, R.num("2"))) do
                    local v_rest = _item
                    do local unused = R.call(simp_Codegen__collect_pat_locals, v_rest, v_out) end
                end
            elseif R.bin("==", v_tag, "ptag") then
                for _item in R.iter(R.get(v_pat, R.num("2"))) do
                    local v_item = _item
                    do local unused = R.call(simp_Codegen__collect_pat_locals, v_item, v_out) end
                end
            elseif R.bin("==", v_tag, "ptuple") then
                for _item in R.iter(R.get(v_pat, R.num("1"))) do
                    local v_item = _item
                    do local unused = R.call(simp_Codegen__collect_pat_locals, v_item, v_out) end
                end
            elseif R.bin("==", v_tag, "pmap") then
                for _item in R.iter(R.get(v_pat, R.num("2"))) do
                    local v_key = _item
                    do local unused = R.call(simp_Codegen__collect_expr_locals, v_key, v_out) end
                end
                for _item in R.iter(R.get(v_pat, R.num("3"))) do
                    local v_child = _item
                    do local unused = R.call(simp_Codegen__collect_pat_locals, v_child, v_out) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for collect_pat_locals")
end)
simp_Codegen__collect_expr_locals = R.fn("collect_expr_locals", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "out"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_out = R.patternArg(A,K,1, "out")
            local v_tag = R.get(v_node, R.num("0"))
            if R.bin("==", v_tag, "closure") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_p = _item
                    do local unused = R.call(simp_Codegen__collect_pat_locals, v_p, v_out) end
                end
                do local unused = R.call(simp_Codegen__collect_stmt_locals, R.get(v_node, R.num("2")), v_out) end
            elseif R.bin("==", v_tag, "ifexpr") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_br = _item
                    do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_br, R.num("0")), v_out) end
                    do local unused = R.call(simp_Codegen__collect_stmt_locals, R.get(v_br, R.num("1")), v_out) end
                end
                do local unused = R.call(simp_Codegen__collect_stmt_locals, R.get(v_node, R.num("2")), v_out) end
            elseif R.bin("==", v_tag, "matchexpr") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_sub = _item
                    do local unused = R.call(simp_Codegen__collect_expr_locals, v_sub, v_out) end
                end
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_arm = _item
                    do local unused = R.call(simp_Codegen__collect_pat_locals, R.get(v_arm, R.num("0")), v_out) end
                    for _item in R.iter(R.get(v_arm, R.num("1"))) do
                        local v_g = _item
                        do local unused = R.call(simp_Codegen__collect_expr_locals, v_g, v_out) end
                    end
                    do local unused = R.call(simp_Codegen__collect_stmt_locals, R.get(v_arm, R.num("2")), v_out) end
                end
            elseif R.bin("==", v_tag, "loopexpr") then
                do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_node, R.num("2")), v_out) end
                if R.bin(">", R.call(P["len"], R.get(v_node, R.num("3"))), R.num("0")) then
                    do local unused = R.call(simp_Codegen__collect_pat_locals, R.get(v_node, R.num("3")), v_out) end
                end
                if R.bin(">", R.call(P["len"], R.get(v_node, R.num("4"))), R.num("0")) then
                    do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_node, R.num("4")), v_out) end
                end
                do local unused = R.call(simp_Codegen__collect_stmt_locals, R.get(v_node, R.num("5")), v_out) end
            elseif R.bin("==", v_tag, "call") then
                do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_node, R.num("1")), v_out) end
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_a = _item
                    do local unused = R.call(simp_Codegen__collect_expr_locals, v_a, v_out) end
                end
            elseif R.bin("==", v_tag, "field") then
                do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_node, R.num("1")), v_out) end
            elseif R.bin("==", v_tag, "index") then
                do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_node, R.num("1")), v_out) end
                do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_node, R.num("2")), v_out) end
            elseif (R.bin("==", v_tag, "list") or R.bin("==", v_tag, "tuple")) then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_x = _item
                    do local unused = R.call(simp_Codegen__collect_expr_locals, v_x, v_out) end
                end
            elseif R.bin("==", v_tag, "maplit") then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_k = _item
                    do local unused = R.call(simp_Codegen__collect_expr_locals, v_k, v_out) end
                end
                for _item in R.iter(R.get(v_node, R.num("3"))) do
                    local v_v = _item
                    do local unused = R.call(simp_Codegen__collect_expr_locals, v_v, v_out) end
                end
            elseif R.bin("==", v_tag, "unary") then
                do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_node, R.num("2")), v_out) end
            elseif R.bin("==", v_tag, "binary") then
                do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_node, R.num("2")), v_out) end
                do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_node, R.num("3")), v_out) end
            elseif R.bin("==", v_tag, "propagate") then
                do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_node, R.num("1")), v_out) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for collect_expr_locals")
end)
simp_Codegen__collect_stmt_locals = R.fn("collect_stmt_locals", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "out"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_out = R.patternArg(A,K,1, "out")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                local v_tag = R.get(v_st, R.num("0"))
                if R.bin("==", v_tag, "decl") then
                    do local unused = R.call(simp_Codegen__add_local_name, v_out, R.get(v_st, R.num("1"))) end
                    do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "decl_typed") then
                    do local unused = R.call(simp_Codegen__add_local_name, v_out, R.get(v_st, R.num("1"))) end
                    do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_st, R.num("3")), v_out) end
                elseif R.bin("==", v_tag, "destructure") then
                    do local unused = R.call(simp_Codegen__collect_pat_locals, R.get(v_st, R.num("1")), v_out) end
                    do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "labeled") then
                    do local unused = R.call(simp_Codegen__collect_stmt_locals, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "assign") then
                    if R.bin("==", R.get(R.get(v_st, R.num("1")), R.num("0")), "var") then
                        do local unused = R.call(simp_Codegen__add_local_name, v_out, R.get(R.get(v_st, R.num("1")), R.num("1"))) end
                    end
                    do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "expr") then
                    do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_st, R.num("1")), v_out) end
                elseif R.bin("==", v_tag, "return") then
                    do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_st, R.num("1")), v_out) end
                elseif R.bin("==", v_tag, "break_value") then
                    do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_st, R.num("1")), v_out) end
                elseif R.bin("==", v_tag, "if") then
                    for _item in R.iter(R.get(v_st, R.num("1"))) do
                        local v_br = _item
                        do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_br, R.num("0")), v_out) end
                        do local unused = R.call(simp_Codegen__collect_stmt_locals, R.get(v_br, R.num("1")), v_out) end
                    end
                    do local unused = R.call(simp_Codegen__collect_stmt_locals, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "while") then
                    do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_st, R.num("1")), v_out) end
                    do local unused = R.call(simp_Codegen__collect_stmt_locals, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "for") then
                    do local unused = R.call(simp_Codegen__collect_pat_locals, R.get(v_st, R.num("1")), v_out) end
                    do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_st, R.num("2")), v_out) end
                    do local unused = R.call(simp_Codegen__collect_stmt_locals, R.get(v_st, R.num("3")), v_out) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for collect_stmt_locals")
end)
simp_Codegen__copy_list = R.fn("copy_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_out = R.list()
            for _item in R.iter(v_items) do
                local v_item = _item
                do local unused = R.call(P["push_back"], v_out, v_item) end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for copy_list")
end)
simp_Codegen__ctx_extra = R.fn("ctx_extra", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "idx"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_idx = R.patternArg(A,K,1, "idx")
            if R.bin(">", R.call(P["len"], v_ctx), v_idx) then
                do return R.get(v_ctx, v_idx) end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for ctx_extra")
end)
simp_Codegen__child_ctx = R.fn("child_ctx", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "extra"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_extra = R.patternArg(A,K,1, "extra")
            local v_names = R.call(simp_Codegen__copy_list, R.call(simp_Codegen__ctx_extra, v_ctx, R.num("5")))
            for _item in R.iter(v_extra) do
                local v_n = _item
                do local unused = R.call(simp_Codegen__add_local_name, v_names, v_n) end
            end
            local v_labels = R.call(simp_Codegen__copy_list, R.call(simp_Codegen__ctx_extra, v_ctx, R.num("6")))
            do return R.list(R.get(v_ctx, R.num("0")), R.get(v_ctx, R.num("1")), R.get(v_ctx, R.num("2")), R.get(v_ctx, R.num("3")), R.get(v_ctx, R.num("4")), v_names, v_labels, R.call(simp_Codegen__copy_list, R.call(simp_Codegen__ctx_extra, v_ctx, R.num("7"))), R.call(simp_Codegen__copy_list, R.call(simp_Codegen__ctx_extra, v_ctx, R.num("8"))), R.call(simp_Codegen__copy_list, R.call(simp_Codegen__ctx_extra, v_ctx, R.num("9")))) end
            do return R.None end
        end
    end
    error("no matching clause for child_ctx")
end)
simp_Codegen__child_label_ctx = R.fn("child_label_ctx", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "label"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_label = R.patternArg(A,K,1, "label")
            local v_labels = R.call(simp_Codegen__copy_list, R.call(simp_Codegen__ctx_extra, v_ctx, R.num("6")))
            do local unused = R.call(P["push_back"], v_labels, v_label) end
            local v_names = R.call(simp_Codegen__copy_list, R.call(simp_Codegen__ctx_extra, v_ctx, R.num("5")))
            do return R.list(R.get(v_ctx, R.num("0")), R.get(v_ctx, R.num("1")), R.get(v_ctx, R.num("2")), R.get(v_ctx, R.num("3")), R.get(v_ctx, R.num("4")), v_names, v_labels, R.call(simp_Codegen__copy_list, R.call(simp_Codegen__ctx_extra, v_ctx, R.num("7"))), R.call(simp_Codegen__copy_list, R.call(simp_Codegen__ctx_extra, v_ctx, R.num("8"))), R.call(simp_Codegen__copy_list, R.call(simp_Codegen__ctx_extra, v_ctx, R.num("9")))) end
            do return R.None end
        end
    end
    error("no matching clause for child_label_ctx")
end)
simp_Codegen__label_present = R.fn("label_present", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "label"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_label = R.patternArg(A,K,1, "label")
            if R.bin("<=", R.call(P["len"], v_ctx), R.num("6")) then
                do return false end
            end
            for _item in R.iter(R.get(v_ctx, R.num("6"))) do
                local v_item = _item
                if R.bin("==", v_item, v_label) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for label_present")
end)
simp_Codegen__alias_target = R.fn("alias_target", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name", "ctx"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            for _item in R.iter(R.get(v_ctx, R.num("4"))) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_name) then
                    do return R.get(v_pair, R.num("1")) end
                end
            end
            for _item in R.iter(R.get(v_ctx, R.num("1"))) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_name) then
                    do return R.get(v_pair, R.num("1")) end
                end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for alias_target")
end)
simp_Codegen__module_field_target = R.fn("module_field_target", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "field", "ctx"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_field = R.patternArg(A,K,1, "field")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            for _item in R.iter(R.get(v_ctx, R.num("2"))) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_root) then
                    if R.call(simp_Codegen__in_list, R.get(v_pair, R.num("1")), v_field) then
                        do return R.bin("+", R.bin("+", R.bin("+", "simp_", v_root), "__"), v_field) end
                    end
                end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for module_field_target")
end)
simp_Codegen__lua_quote = R.fn("lua_quote", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_parts = R.list()
            do local unused = R.call(P["push_back"], v_parts, "\"") end
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_s)
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i)
                if R.bin("==", v_c, R.num("34")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\\"") end
                elseif R.bin("==", v_c, R.num("92")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\\\") end
                elseif R.bin("==", v_c, R.num("10")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\n") end
                elseif R.bin("==", v_c, R.num("13")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\r") end
                elseif R.bin("==", v_c, R.num("9")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\t") end
                else
                    do local unused = R.call(P["push_back"], v_parts, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_i, v_i)) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do local unused = R.call(P["push_back"], v_parts, "\"") end
            do return R.call(P["join"], v_parts, "") end
            do return R.None end
        end
    end
    error("no matching clause for lua_quote")
end)
simp_Codegen__trim_text = R.fn("trim_text", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_a = R.num("1")
            local v_b = R.call(P["len"], v_s)
            while (R.bin("<=", v_a, v_b) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("10"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("13")))) do
                v_a = R.bin("+", v_a, R.num("1"))
            end
            while (R.bin(">=", v_b, v_a) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("10"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("13")))) do
                v_b = R.bin("-", v_b, R.num("1"))
            end
            if R.bin("<", v_b, v_a) then
                do return "" end
            end
            do return R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_a, v_b) end
            do return R.None end
        end
    end
    error("no matching clause for trim_text")
end)
simp_Codegen__interpolation_end = R.fn("interpolation_end", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"raw", "open_at", "last"},false,false) then
            local v_raw = R.patternArg(A,K,0, "raw")
            local v_open_at = R.patternArg(A,K,1, "open_at")
            local v_last = R.patternArg(A,K,2, "last")
            local v_depth = R.num("1")
            local v_j = R.bin("+", v_open_at, R.num("1"))
            local v_quote = R.num("0")
            while R.bin("<=", v_j, v_last) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_raw, v_j)
                if R.bin("!=", v_quote, R.num("0")) then
                    if R.bin("==", v_c, R.num("92")) then
                        v_j = R.bin("+", v_j, R.num("2"))
                    elseif R.bin("==", v_c, v_quote) then
                        v_quote = R.num("0")
                        v_j = R.bin("+", v_j, R.num("1"))
                    else
                        v_j = R.bin("+", v_j, R.num("1"))
                    end
                elseif (R.bin("==", v_c, R.num("34")) or R.bin("==", v_c, R.num("96"))) then
                    v_quote = v_c
                    v_j = R.bin("+", v_j, R.num("1"))
                elseif R.bin("==", v_c, R.num("123")) then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                    v_j = R.bin("+", v_j, R.num("1"))
                elseif R.bin("==", v_c, R.num("125")) then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                    if R.bin("==", v_depth, R.num("0")) then
                        do return v_j end
                    end
                    v_j = R.bin("+", v_j, R.num("1"))
                else
                    v_j = R.bin("+", v_j, R.num("1"))
                end
            end
            do local unused = R.call(simp_Parser__fail, "unterminated string interpolation") end
            do return v_last end
            do return R.None end
        end
    end
    error("no matching clause for interpolation_end")
end)
simp_Codegen__cg_string = R.fn("cg_string", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"raw", "ctx"},false,false) then
            local v_raw = R.patternArg(A,K,0, "raw")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_last = R.bin("-", R.call(P["len"], v_raw), R.num("1"))
            local v_parts = R.list()
            local v_buf = R.list()
            local v_i = R.num("2")
            while R.bin("<=", v_i, v_last) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_raw, v_i)
                if R.bin("==", v_c, R.num("92")) then
                    if R.bin(">", R.bin("+", v_i, R.num("1")), v_last) then
                        do local unused = R.call(simp_Parser__fail, "unterminated string escape") end
                    end
                    local v_n = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_raw, R.bin("+", v_i, R.num("1")))
                    if R.bin("==", v_n, R.num("110")) then
                        do local unused = R.call(P["push_back"], v_buf, R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("10"))) end
                    elseif R.bin("==", v_n, R.num("116")) then
                        do local unused = R.call(P["push_back"], v_buf, R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("9"))) end
                    elseif R.bin("==", v_n, R.num("114")) then
                        do local unused = R.call(P["push_back"], v_buf, R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("13"))) end
                    elseif ((((((R.bin("==", v_n, R.num("92")) or R.bin("==", v_n, R.num("34"))) or R.bin("==", v_n, R.num("39"))) or R.bin("==", v_n, R.num("123"))) or R.bin("==", v_n, R.num("125"))) or R.bin("==", v_n, R.num("36"))) or R.bin("==", v_n, R.num("35"))) then
                        do local unused = R.call(P["push_back"], v_buf, R.dot(R.field(R["Lua"], "string"), "char", v_char, v_n)) end
                    else
                        do local unused = R.call(simp_Parser__fail, R.bin("+", "invalid string escape near ", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_raw, v_i, R.bin("+", v_i, R.num("1"))))) end
                    end
                    v_i = R.bin("+", v_i, R.num("2"))
                elseif (R.bin("==", v_c, R.num("123")) or (((R.bin("==", v_c, R.num("36")) or R.bin("==", v_c, R.num("35"))) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_last)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_raw, R.bin("+", v_i, R.num("1"))), R.num("123")))) then
                    local v_open_at = v_i
                    if (R.bin("==", v_c, R.num("36")) or R.bin("==", v_c, R.num("35"))) then
                        v_open_at = R.bin("+", v_i, R.num("1"))
                    end
                    if R.bin(">", R.call(P["len"], v_buf), R.num("0")) then
                        do local unused = R.call(P["push_back"], v_parts, R.call(simp_Codegen__lua_quote, R.call(P["join"], v_buf, ""))) end
                        v_buf = R.list()
                    end
                    local v_close_at = R.call(simp_Codegen__interpolation_end, v_raw, v_open_at, v_last)
                    local v_frag = R.call(simp_Codegen__trim_text, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_raw, R.bin("+", v_open_at, R.num("1")), R.bin("-", v_close_at, R.num("1"))))
                    if R.bin("==", v_frag, "") then
                        do local unused = R.call(simp_Parser__fail, "empty string interpolation") end
                    end
                    local v_toks = R.call(simp_Lexer__lex, v_frag)
                    local v_frag_ps = R.list(v_toks, R.num("0"), false, R.list())
                    local v_expr_node = R.call(simp_Parser__parse_expr, v_frag_ps)
                    do local unused = R.call(P["push_back"], v_parts, R.bin("+", R.bin("+", "R.str(", R.call(simp_Codegen__cg_expr, v_expr_node, v_ctx)), ")")) end
                    v_i = R.bin("+", v_close_at, R.num("1"))
                else
                    do local unused = R.call(P["push_back"], v_buf, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_raw, v_i, v_i)) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            if R.bin(">", R.call(P["len"], v_buf), R.num("0")) then
                do local unused = R.call(P["push_back"], v_parts, R.call(simp_Codegen__lua_quote, R.call(P["join"], v_buf, ""))) end
            end
            if R.bin("==", R.call(P["len"], v_parts), R.num("0")) then
                do return "\"\"" end
            end
            if R.bin("==", R.call(P["len"], v_parts), R.num("1")) then
                do return R.get(v_parts, R.num("0")) end
            end
            do return R.bin("+", R.bin("+", "(", R.call(P["join"], v_parts, " .. ")), ")") end
            do return R.None end
        end
    end
    error("no matching clause for cg_string")
end)
simp_Codegen__spaces = R.fn("spaces", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"level"},false,false) then
            local v_level = R.patternArg(A,K,0, "level")
            local v_parts = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, v_level) do
                do local unused = R.call(P["push_back"], v_parts, "    ") end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.call(P["join"], v_parts, "") end
            do return R.None end
        end
    end
    error("no matching clause for spaces")
end)
simp_Codegen__cg_closure_body = R.fn("cg_closure_body", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "body", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_body = R.patternArg(A,K,1, "body")
            local v_level = R.patternArg(A,K,2, "level")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_body)) do
                local v_st = R.get(v_body, v_i)
                if (R.bin("==", v_i, R.bin("-", R.call(P["len"], v_body), R.num("1"))) and R.bin("==", R.get(v_st, R.num("0")), "expr")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.call(simp_Codegen__spaces, v_level), "do return "), R.call(simp_Codegen__cg_expr, R.get(v_st, R.num("1")), v_ctx)), " end")) end
                else
                    do local unused = R.call(simp_Codegen__cg_stmt, v_lines, v_st, v_level, v_ctx) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.call(simp_Codegen__spaces, v_level), "do return R.None end")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_closure_body")
end)
simp_Codegen__cg_closure = R.fn("cg_closure", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_params = R.get(v_node, R.num("1"))
            local v_body = R.get(v_node, R.num("2"))
            local v_extra = R.list()
            for _item in R.iter(v_params) do
                local v_p = _item
                do local unused = R.call(simp_Codegen__collect_pat_locals, v_p, v_extra) end
            end
            do local unused = R.call(simp_Codegen__collect_stmt_locals, v_body, v_extra) end
            local v_cctx = R.call(simp_Codegen__child_ctx, v_ctx, v_extra)
            R.set(v_cctx, R.num("7"), R.list())
            R.set(v_cctx, R.num("8"), R.list())
            local v_names = R.list()
            for _item in R.iter(v_params) do
                local v_p = _item
                do local unused = R.call(P["push_back"], v_names, R.call(simp_Codegen__pat_arg_name, v_p)) end
            end
            local v_spec = R.bin("+", R.bin("+", "{", R.call(P["join"], v_names, ", ")), "}")
            local v_conds = R.list()
            local v_binds = R.list()
            local v_seen = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_params)) do
                local v_pname = R.call(simp_Codegen__pat_arg_name, R.get(v_params, v_i))
                local v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternArg(A,K,", R.call(R["str"], v_i)), ", "), v_pname), ")")
                local v_res = R.call(simp_Codegen__pat_code, R.get(v_params, v_i), v_val, v_seen, v_cctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                end
                for _item in R.iter(R.get(v_res, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_binds, v_b) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            local v_cond = R.bin("+", R.bin("+", "R.patternArgs(A,K,", v_spec), ",false,false)")
            if R.bin(">", R.call(P["len"], v_conds), R.num("0")) then
                v_cond = R.bin("+", R.bin("+", v_cond, " and "), R.call(P["join"], v_conds, " and "))
            end
            local v_lines = R.list(R.bin("+", R.bin("+", "R.fn(", R.call(simp_Codegen__lua_quote, "<closure>")), ",function(...) local A,K=R.args(...)"))
            do local unused = R.call(P["push_back"], v_lines, "    local G={}") end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    if ", v_cond), " then")) end
            for _item in R.iter(v_binds) do
                local v_b = _item
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", "        ", v_b)) end
            end
            do local unused = R.call(simp_Codegen__cg_closure_body, v_lines, v_body, R.num("3"), v_cctx) end
            do local unused = R.call(P["push_back"], v_lines, "    end") end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    error(", R.call(simp_Codegen__lua_quote, "no matching clause for <closure>")), ")")) end
            do local unused = R.call(P["push_back"], v_lines, "end)") end
            do return R.call(P["join"], v_lines, "\n") end
            do return R.None end
        end
    end
    error("no matching clause for cg_closure")
end)
simp_Codegen__cg_args = R.fn("cg_args", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"args", "ctx"},false,false) then
            local v_args = R.patternArg(A,K,0, "args")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            if R.bin("==", R.call(P["len"], v_args), R.num("0")) then
                do return "" end
            end
            local v_parts = R.list()
            for _item in R.iter(v_args) do
                local v_a = _item
                do local unused = R.call(P["push_back"], v_parts, R.call(simp_Codegen__cg_expr, v_a, v_ctx)) end
            end
            do return R.bin("+", ", ", R.call(P["join"], v_parts, ", ")) end
            do return R.None end
        end
    end
    error("no matching clause for cg_args")
end)
simp_Codegen__cg_expr = R.fn("cg_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_tag = R.get(v_node, R.num("0"))
            if R.bin("==", v_tag, "num") then
                do return R.bin("+", R.bin("+", "R.num(", R.call(simp_Codegen__lua_quote, R.get(v_node, R.num("1")))), ")") end
            end
            if R.bin("==", v_tag, "str") then
                local v_raw = R.get(v_node, R.num("1"))
                if R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_raw, R.num("1"), R.num("1")), "`") then
                    local v_inner = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_raw, R.num("2"), R.bin("-", R.call(P["len"], v_raw), R.num("1")))
                    do return R.call(simp_Codegen__lua_quote, v_inner) end
                end
                do return R.call(simp_Codegen__cg_string, v_raw, v_ctx) end
            end
            if R.bin("==", v_tag, "bool") then
                do return R.get(v_node, R.num("1")) end
            end
            if R.bin("==", v_tag, "none") then
                do return "R.None" end
            end
            if R.bin("==", v_tag, "atom") then
                do return R.bin("+", R.bin("+", "R.atom(", R.call(simp_Codegen__lua_quote, R.get(v_node, R.num("1")))), ")") end
            end
            if R.bin("==", v_tag, "var") then
                local v_name = R.get(v_node, R.num("1"))
                if (R.bin(">", R.call(P["len"], v_ctx), R.num("5")) and R.call(simp_Codegen__in_list, R.get(v_ctx, R.num("5")), v_name)) then
                    do return R.bin("+", "v_", v_name) end
                end
                local v_alias = R.call(simp_Codegen__alias_target, v_name, v_ctx)
                if R.bin("!=", v_alias, "") then
                    do return v_alias end
                end
                if R.call(simp_Codegen__is_user_fn, v_name, v_ctx) then
                    do return R.bin("+", "simp_", v_name) end
                end
                if R.call(simp_Codegen__is_builtin, v_name) then
                    do return R.call(simp_Codegen__builtin_ref, v_name) end
                end
                do return R.bin("+", "v_", v_name) end
            end
            if R.bin("==", v_tag, "list") then
                local v_items = R.get(v_node, R.num("1"))
                local v_parts = R.list()
                for _item in R.iter(v_items) do
                    local v_x = _item
                    do local unused = R.call(P["push_back"], v_parts, R.call(simp_Codegen__cg_expr, v_x, v_ctx)) end
                end
                do return R.bin("+", R.bin("+", "R.list(", R.call(P["join"], v_parts, ", ")), ")") end
            end
            if R.bin("==", v_tag, "tuple") then
                local v_items = R.get(v_node, R.num("1"))
                local v_parts = R.list()
                for _item in R.iter(v_items) do
                    local v_x = _item
                    do local unused = R.call(P["push_back"], v_parts, R.call(simp_Codegen__cg_expr, v_x, v_ctx)) end
                end
                do return R.bin("+", R.bin("+", "R.tuple(", R.call(P["join"], v_parts, ", ")), ")") end
            end
            if R.bin("==", v_tag, "propagate") then
                do return R.bin("+", R.bin("+", "R.propagate(", R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("1")), v_ctx)), ")") end
            end
            if R.bin("==", v_tag, "field") then
                local v_base = R.get(v_node, R.num("1"))
                if (R.bin("==", R.get(v_base, R.num("0")), "var") and (not (R.bin(">", R.call(P["len"], v_ctx), R.num("5")) and R.call(simp_Codegen__in_list, R.get(v_ctx, R.num("5")), R.get(v_base, R.num("1")))))) then
                    local v_target = R.call(simp_Codegen__module_field_target, R.get(v_base, R.num("1")), R.get(v_node, R.num("2")), v_ctx)
                    if R.bin("!=", v_target, "") then
                        do return v_target end
                    end
                end
                do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.field(", R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("1")), v_ctx)), ", "), R.call(simp_Codegen__lua_quote, R.get(v_node, R.num("2")))), ")") end
            end
            if R.bin("==", v_tag, "index") then
                do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.get(", R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("1")), v_ctx)), ", "), R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("2")), v_ctx)), ")") end
            end
            if R.bin("==", v_tag, "call") then
                local v_fn = R.get(v_node, R.num("1"))
                if R.bin("==", R.get(v_fn, R.num("0")), "field") then
                    local v_base = R.get(v_fn, R.num("1"))
                    local v_fname = R.get(v_fn, R.num("2"))
                    if (R.bin("==", R.get(v_base, R.num("0")), "var") and (not (R.bin(">", R.call(P["len"], v_ctx), R.num("5")) and R.call(simp_Codegen__in_list, R.get(v_ctx, R.num("5")), R.get(v_base, R.num("1")))))) then
                        local v_target = R.call(simp_Codegen__module_field_target, R.get(v_base, R.num("1")), v_fname, v_ctx)
                        if R.bin("!=", v_target, "") then
                            do return R.bin("+", R.bin("+", R.bin("+", "R.call(", v_target), R.call(simp_Codegen__cg_args, R.get(v_node, R.num("2")), v_ctx)), ")") end
                        end
                    end
                    local v_fallback = R.bin("+", "v_", v_fname)
                    if (R.bin(">", R.call(P["len"], v_ctx), R.num("5")) and R.call(simp_Codegen__in_list, R.get(v_ctx, R.num("5")), v_fname)) then
                        v_fallback = R.bin("+", "v_", v_fname)
                    else
                        local v_alias = R.call(simp_Codegen__alias_target, v_fname, v_ctx)
                        if R.bin("!=", v_alias, "") then
                            v_fallback = v_alias
                        elseif R.call(simp_Codegen__is_user_fn, v_fname, v_ctx) then
                            v_fallback = R.bin("+", "simp_", v_fname)
                        elseif R.call(simp_Codegen__is_builtin, v_fname) then
                            v_fallback = R.call(simp_Codegen__builtin_ref, v_fname)
                        end
                    end
                    do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.dot(", R.call(simp_Codegen__cg_expr, v_base, v_ctx)), ", "), R.call(simp_Codegen__lua_quote, v_fname)), ", "), v_fallback), R.call(simp_Codegen__cg_args, R.get(v_node, R.num("2")), v_ctx)), ")") end
                end
                do return R.bin("+", R.bin("+", R.bin("+", "R.call(", R.call(simp_Codegen__cg_expr, v_fn, v_ctx)), R.call(simp_Codegen__cg_args, R.get(v_node, R.num("2")), v_ctx)), ")") end
            end
            if R.bin("==", v_tag, "closure") then
                do return R.call(simp_Codegen__cg_closure, v_node, v_ctx) end
            end
            if R.bin("==", v_tag, "maplit") then
                local v_typ = R.get(v_node, R.num("1"))
                local v_map_keys = R.get(v_node, R.num("2"))
                local v_vals = R.get(v_node, R.num("3"))
                local v_flat = R.list()
                local v_i = R.num("0")
                while R.bin("<", v_i, R.call(P["len"], v_map_keys)) do
                    do local unused = R.call(P["push_back"], v_flat, R.call(simp_Codegen__cg_expr, R.get(v_map_keys, v_i), v_ctx)) end
                    do local unused = R.call(P["push_back"], v_flat, R.call(simp_Codegen__cg_expr, R.get(v_vals, v_i), v_ctx)) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.map(", R.call(simp_Codegen__lua_quote, v_typ)), ",{"), R.call(P["join"], v_flat, ",")), "})") end
            end
            if R.bin("==", v_tag, "ifexpr") then
                do return R.call(simp_Codegen__cg_if_expr, v_node, v_ctx) end
            end
            if R.bin("==", v_tag, "matchexpr") then
                do return R.call(simp_Codegen__cg_match_expr, v_node, v_ctx) end
            end
            if R.bin("==", v_tag, "loopexpr") then
                do return R.call(simp_Codegen__cg_loop_expr, v_node, v_ctx) end
            end
            if R.bin("==", v_tag, "unary") then
                local v_oper = R.get(v_node, R.num("1"))
                local v_x = R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("2")), v_ctx)
                if (R.bin("==", v_oper, "not") or R.bin("==", v_oper, "!")) then
                    do return R.bin("+", R.bin("+", "(not ", v_x), ")") end
                end
                if R.bin("==", v_oper, "-") then
                    do return R.bin("+", R.bin("+", "R.neg(", v_x), ")") end
                end
                do return v_x end
            end
            if R.bin("==", v_tag, "binary") then
                local v_oper = R.get(v_node, R.num("1"))
                local v_l = R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("2")), v_ctx)
                local v_r = R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("3")), v_ctx)
                if (R.bin("==", v_oper, "and") or R.bin("==", v_oper, "&&")) then
                    do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "(", v_l), " and "), v_r), ")") end
                end
                if (R.bin("==", v_oper, "or") or R.bin("==", v_oper, "||")) then
                    do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "(", v_l), " or "), v_r), ")") end
                end
                do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.bin(", R.call(simp_Codegen__lua_quote, v_oper)), ", "), v_l), ", "), v_r), ")") end
            end
            do return "R.None" end
            do return R.None end
        end
    end
    error("no matching clause for cg_expr")
end)
simp_Codegen__cg_body = R.fn("cg_body", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "stmts", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_stmts = R.patternArg(A,K,1, "stmts")
            local v_level = R.patternArg(A,K,2, "level")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                do local unused = R.call(simp_Codegen__cg_stmt, v_lines, v_st, v_level, v_ctx) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_body")
end)
simp_Codegen__cg_stmt = R.fn("cg_stmt", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "node", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_node = R.patternArg(A,K,1, "node")
            local v_level = R.patternArg(A,K,2, "level")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_pad = R.call(simp_Codegen__spaces, v_level)
            local v_tag = R.get(v_node, R.num("0"))
            if R.bin("==", v_tag, "decl") then
                if R.bin("==", v_level, R.num("0")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "v_"), R.get(v_node, R.num("1"))), " = "), R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("2")), v_ctx))) end
                else
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "local v_"), R.get(v_node, R.num("1"))), " = "), R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("2")), v_ctx))) end
                end
            elseif R.bin("==", v_tag, "decl_typed") then
                local v_enc = R.call(simp_Types__type_encode, R.get(v_node, R.num("2")), R.call(simp_Codegen__ctx_extra, v_ctx, R.num("9")), R.call(simp_Codegen__ctx_extra, v_ctx, R.num("7")))
                local v_disp = R.call(simp_Types__type_display, R.get(v_node, R.num("2")), R.call(simp_Codegen__ctx_extra, v_ctx, R.num("9")), R.call(simp_Codegen__ctx_extra, v_ctx, R.num("7")))
                local v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.typed(", R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("3")), v_ctx)), ","), R.call(simp_Codegen__lua_quote, v_enc)), ",nil,"), R.call(simp_Codegen__lua_quote, v_disp)), ")")
                if R.bin("==", v_level, R.num("0")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "v_"), R.get(v_node, R.num("1"))), " = "), v_val)) end
                else
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "local v_"), R.get(v_node, R.num("1"))), " = "), v_val)) end
                end
            elseif R.bin("==", v_tag, "destructure") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", v_pad, "local _destructure = "), R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("2")), v_ctx))) end
                local v_seen = R.list()
                local v_res = R.call(simp_Codegen__pat_code, R.get(v_node, R.num("1")), "_destructure", v_seen, v_ctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "if not ("), R.get(v_res, R.num("0"))), ") then error("), R.call(simp_Codegen__lua_quote, "pattern match failed")), ") end")) end
                end
                for _item in R.iter(R.get(v_res, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, v_b)) end
                end
            elseif R.bin("==", v_tag, "labeled") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "do")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "    local unused = (function()")) end
                local v_lctx = R.call(simp_Codegen__child_label_ctx, v_ctx, R.get(v_node, R.num("1")))
                do local unused = R.call(simp_Codegen__cg_body, v_lines, R.get(v_node, R.num("2")), R.bin("+", v_level, R.num("2")), v_lctx) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "    end)()")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "end")) end
            elseif R.bin("==", v_tag, "break_label") then
                if R.call(simp_Codegen__label_present, v_ctx, R.get(v_node, R.num("1"))) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "do return end")) end
                else
                    do local unused = R.call(simp_Parser__fail, R.bin("+", "unknown break label ", R.get(v_node, R.num("1")))) end
                end
            elseif R.bin("==", v_tag, "assign") then
                local v_target = R.get(v_node, R.num("1"))
                if R.bin("==", R.get(v_target, R.num("0")), "var") then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "v_"), R.get(v_target, R.num("1"))), " = "), R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("2")), v_ctx))) end
                elseif R.bin("==", R.get(v_target, R.num("0")), "index") then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "R.set("), R.call(simp_Codegen__cg_expr, R.get(v_target, R.num("1")), v_ctx)), ", "), R.call(simp_Codegen__cg_expr, R.get(v_target, R.num("2")), v_ctx)), ", "), R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("2")), v_ctx)), ")")) end
                else
                    do local unused = R.call(simp_Parser__fail, "unsupported assignment target") end
                end
            elseif R.bin("==", v_tag, "expr") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "do local unused = "), R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("1")), v_ctx)), " end")) end
            elseif R.bin("==", v_tag, "return") then
                local v_val = R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("1")), v_ctx)
                if R.bin(">", R.call(P["len"], R.call(simp_Codegen__ctx_extra, v_ctx, R.num("8"))), R.num("0")) then
                    local v_enc = R.call(simp_Types__type_encode, R.get(v_ctx, R.num("8")), R.call(simp_Codegen__ctx_extra, v_ctx, R.num("9")), R.call(simp_Codegen__ctx_extra, v_ctx, R.num("7")))
                    local v_disp = R.call(simp_Types__type_display, R.get(v_ctx, R.num("8")), R.call(simp_Codegen__ctx_extra, v_ctx, R.num("9")), R.call(simp_Codegen__ctx_extra, v_ctx, R.num("7")))
                    v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.typed(", v_val), ","), R.call(simp_Codegen__lua_quote, v_enc)), ",G,"), R.call(simp_Codegen__lua_quote, v_disp)), ")")
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "do return "), v_val), " end")) end
            elseif R.bin("==", v_tag, "break") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "do break end")) end
            elseif R.bin("==", v_tag, "break_value") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "do _result = "), R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("1")), v_ctx)), "; break end")) end
            elseif R.bin("==", v_tag, "if") then
                local v_branches = R.get(v_node, R.num("1"))
                local v_else_body = R.get(v_node, R.num("2"))
                local v_first = true
                for _item in R.iter(v_branches) do
                    local v_br = _item
                    if v_first then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "if "), R.call(simp_Codegen__cg_expr, R.get(v_br, R.num("0")), v_ctx)), " then")) end
                        v_first = false
                    else
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "elseif "), R.call(simp_Codegen__cg_expr, R.get(v_br, R.num("0")), v_ctx)), " then")) end
                    end
                    do local unused = R.call(simp_Codegen__cg_body, v_lines, R.get(v_br, R.num("1")), R.bin("+", v_level, R.num("1")), v_ctx) end
                end
                if R.bin(">", R.call(P["len"], v_else_body), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "else")) end
                    do local unused = R.call(simp_Codegen__cg_body, v_lines, v_else_body, R.bin("+", v_level, R.num("1")), v_ctx) end
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "end")) end
            elseif R.bin("==", v_tag, "while") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "while "), R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("1")), v_ctx)), " do")) end
                do local unused = R.call(simp_Codegen__cg_body, v_lines, R.get(v_node, R.num("2")), R.bin("+", v_level, R.num("1")), v_ctx) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "end")) end
            elseif R.bin("==", v_tag, "for") then
                local v_iter_code = R.call(simp_Codegen__cg_expr, R.get(v_node, R.num("2")), v_ctx)
                if (R.bin(">", R.call(P["len"], v_node), R.num("4")) and R.get(v_node, R.num("4"))) then
                    v_iter_code = R.bin("+", R.bin("+", "R.call(P[\"enumerate\"],", v_iter_code), ")")
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "for _item in R.iter("), v_iter_code), ") do")) end
                local v_seen = R.list()
                local v_res = R.call(simp_Codegen__pat_code, R.get(v_node, R.num("1")), "_item", v_seen, v_ctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "    if "), R.get(v_res, R.num("0"))), " then")) end
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", v_pad, "        "), v_b)) end
                    end
                    do local unused = R.call(simp_Codegen__cg_body, v_lines, R.get(v_node, R.num("3")), R.bin("+", v_level, R.num("2")), v_ctx) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "    end")) end
                else
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", v_pad, "    "), v_b)) end
                    end
                    do local unused = R.call(simp_Codegen__cg_body, v_lines, R.get(v_node, R.num("3")), R.bin("+", v_level, R.num("1")), v_ctx) end
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "end")) end
            elseif R.bin("==", v_tag, "fun") then
                do return R.None end
            elseif R.bin("==", v_tag, "use") then
                do return R.None end
            elseif R.bin("==", v_tag, "typedef") then
                do return R.None end
            else
                do local unused = R.call(simp_Parser__fail, R.bin("+", "unsupported statement ", v_tag)) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_stmt")
end)
simp_Codegen__cg_branch_body = R.fn("cg_branch_body", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "stmts", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_stmts = R.patternArg(A,K,1, "stmts")
            local v_level = R.patternArg(A,K,2, "level")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_stmts)) do
                if (R.bin("==", v_i, R.bin("-", R.call(P["len"], v_stmts), R.num("1"))) and R.bin("==", R.get(R.get(v_stmts, v_i), R.num("0")), "expr")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.call(simp_Codegen__spaces, v_level), "do return "), R.call(simp_Codegen__cg_expr, R.get(R.get(v_stmts, v_i), R.num("1")), v_ctx)), " end")) end
                else
                    do local unused = R.call(simp_Codegen__cg_stmt, v_lines, R.get(v_stmts, v_i), v_level, v_ctx) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.call(simp_Codegen__spaces, v_level), "do return R.None end")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_branch_body")
end)
simp_Codegen__cg_if_expr = R.fn("cg_if_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_lines = R.list("(function()")
            local v_branches = R.get(v_node, R.num("1"))
            local v_else_body = R.get(v_node, R.num("2"))
            local v_first = true
            for _item in R.iter(v_branches) do
                local v_br = _item
                if v_first then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    if ", R.call(simp_Codegen__cg_expr, R.get(v_br, R.num("0")), v_ctx)), " then")) end
                    v_first = false
                else
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    elseif ", R.call(simp_Codegen__cg_expr, R.get(v_br, R.num("0")), v_ctx)), " then")) end
                end
                do local unused = R.call(simp_Codegen__cg_branch_body, v_lines, R.get(v_br, R.num("1")), R.num("2"), v_ctx) end
            end
            if R.bin(">", R.call(P["len"], v_else_body), R.num("0")) then
                do local unused = R.call(P["push_back"], v_lines, "    else") end
                do local unused = R.call(simp_Codegen__cg_branch_body, v_lines, v_else_body, R.num("2"), v_ctx) end
            end
            do local unused = R.call(P["push_back"], v_lines, "    end") end
            do local unused = R.call(P["push_back"], v_lines, "    do return R.None end") end
            do local unused = R.call(P["push_back"], v_lines, "end)()") end
            do return R.call(P["join"], v_lines, "\n") end
            do return R.None end
        end
    end
    error("no matching clause for cg_if_expr")
end)
simp_Codegen__cg_match_expr = R.fn("cg_match_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_lines = R.list("(function()")
            local v_subjects = R.get(v_node, R.num("1"))
            local v_subj = R.call(simp_Codegen__cg_expr, R.get(v_subjects, R.num("0")), v_ctx)
            if R.bin(">", R.call(P["len"], v_subjects), R.num("1")) then
                local v_parts = R.list()
                for _item in R.iter(v_subjects) do
                    local v_sub = _item
                    do local unused = R.call(P["push_back"], v_parts, R.call(simp_Codegen__cg_expr, v_sub, v_ctx)) end
                end
                v_subj = R.bin("+", R.bin("+", "R.tuple(", R.call(P["join"], v_parts, ", ")), ")")
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", "    local _match_val = ", v_subj)) end
            for _item in R.iter(R.get(v_node, R.num("2"))) do
                local v_arm = _item
                local v_pat = R.get(v_arm, R.num("0"))
                local v_guard = R.get(v_arm, R.num("1"))
                local v_body = R.get(v_arm, R.num("2"))
                local v_seen = R.list()
                local v_res = R.call(simp_Codegen__pat_code, v_pat, "_match_val", v_seen, v_ctx)
                local v_cond = R.get(v_res, R.num("0"))
                local v_binds = R.get(v_res, R.num("1"))
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    if ", v_cond), " then")) end
                for _item in R.iter(v_binds) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", "        ", v_b)) end
                end
                if R.bin(">", R.call(P["len"], v_guard), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "        if ", R.call(simp_Codegen__cg_expr, R.get(v_guard, R.num("0")), v_ctx)), " then")) end
                    do local unused = R.call(simp_Codegen__cg_branch_body, v_lines, v_body, R.num("3"), v_ctx) end
                    do local unused = R.call(P["push_back"], v_lines, "        end") end
                else
                    do local unused = R.call(simp_Codegen__cg_branch_body, v_lines, v_body, R.num("2"), v_ctx) end
                end
                do local unused = R.call(P["push_back"], v_lines, "    end") end
            end
            do local unused = R.call(P["push_back"], v_lines, "    do return R.None end") end
            do local unused = R.call(P["push_back"], v_lines, "end)()") end
            do return R.call(P["join"], v_lines, "\n") end
            do return R.None end
        end
    end
    error("no matching clause for cg_match_expr")
end)
simp_Codegen__cg_loop_expr = R.fn("cg_loop_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_lines = R.list("(function()", "    local _result = R.None")
            local v_kind = R.get(v_node, R.num("1"))
            local v_cond = R.get(v_node, R.num("2"))
            local v_pat = R.get(v_node, R.num("3"))
            local v_iter = R.get(v_node, R.num("4"))
            local v_body = R.get(v_node, R.num("5"))
            if R.bin("==", v_kind, "while") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    while ", R.call(simp_Codegen__cg_expr, v_cond, v_ctx)), " do")) end
                do local unused = R.call(simp_Codegen__cg_body, v_lines, v_body, R.num("2"), v_ctx) end
                do local unused = R.call(P["push_back"], v_lines, "    end") end
            elseif R.bin("==", v_kind, "loop") then
                do local unused = R.call(P["push_back"], v_lines, "    while true do") end
                do local unused = R.call(simp_Codegen__cg_body, v_lines, v_body, R.num("2"), v_ctx) end
                do local unused = R.call(P["push_back"], v_lines, "    end") end
            else
                local v_iter_code = R.call(simp_Codegen__cg_expr, v_iter, v_ctx)
                if R.bin("==", v_kind, "efor") then
                    v_iter_code = R.bin("+", R.bin("+", "R.call(P[\"enumerate\"],", v_iter_code), ")")
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    for _item in R.iter(", v_iter_code), ") do")) end
                local v_seen = R.list()
                local v_res = R.call(simp_Codegen__pat_code, v_pat, "_item", v_seen, v_ctx)
                local v_pcond = R.get(v_res, R.num("0"))
                local v_binds = R.get(v_res, R.num("1"))
                if R.bin("!=", v_pcond, "true") then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "        if ", v_pcond), " then")) end
                    for _item in R.iter(v_binds) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", "            ", v_b)) end
                    end
                    do local unused = R.call(simp_Codegen__cg_body, v_lines, v_body, R.num("3"), v_ctx) end
                    do local unused = R.call(P["push_back"], v_lines, "        end") end
                else
                    for _item in R.iter(v_binds) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", "        ", v_b)) end
                    end
                    do local unused = R.call(simp_Codegen__cg_body, v_lines, v_body, R.num("2"), v_ctx) end
                end
                do local unused = R.call(P["push_back"], v_lines, "    end") end
            end
            do local unused = R.call(P["push_back"], v_lines, "    do return _result end") end
            do local unused = R.call(P["push_back"], v_lines, "end)()") end
            do return R.call(P["join"], v_lines, "\n") end
            do return R.None end
        end
    end
    error("no matching clause for cg_loop_expr")
end)
simp_Codegen__seen_find = R.fn("seen_find", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"seen", "name"},false,false) then
            local v_seen = R.patternArg(A,K,0, "seen")
            local v_name = R.patternArg(A,K,1, "name")
            for _item in R.iter(v_seen) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_name) then
                    do return R.get(v_pair, R.num("1")) end
                end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for seen_find")
end)
simp_Codegen__unwrap_pattern = R.fn("unwrap_pattern", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pat"},false,false) then
            local v_pat = R.patternArg(A,K,0, "pat")
            if R.bin("==", R.get(v_pat, R.num("0")), "pann") then
                do return R.call(simp_Codegen__unwrap_pattern, R.get(v_pat, R.num("1"))) end
            end
            do return v_pat end
            do return R.None end
        end
    end
    error("no matching clause for unwrap_pattern")
end)
simp_Codegen__pat_arg_name = R.fn("pat_arg_name", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pat"},false,false) then
            local v_pat = R.patternArg(A,K,0, "pat")
            local v_p = R.call(simp_Codegen__unwrap_pattern, v_pat)
            if R.bin("==", R.get(v_p, R.num("0")), "pvar") then
                do return R.call(simp_Codegen__lua_quote, R.get(v_p, R.num("1"))) end
            end
            do return "false" end
            do return R.None end
        end
    end
    error("no matching clause for pat_arg_name")
end)
simp_Codegen__pat_code = R.fn("pat_code", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pat", "val", "seen", "ctx"},false,false) then
            local v_pat = R.patternArg(A,K,0, "pat")
            local v_val = R.patternArg(A,K,1, "val")
            local v_seen = R.patternArg(A,K,2, "seen")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_tag = R.get(v_pat, R.num("0"))
            if R.bin("==", v_tag, "pann") then
                local v_enc = R.call(simp_Types__type_encode, R.get(v_pat, R.num("2")), R.call(simp_Codegen__ctx_extra, v_ctx, R.num("9")), R.call(simp_Codegen__ctx_extra, v_ctx, R.num("7")))
                local v_res = R.call(simp_Codegen__pat_code, R.get(v_pat, R.num("1")), v_val, v_seen, v_ctx)
                local v_cond = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternTyped(", v_val), ", "), R.call(simp_Codegen__lua_quote, v_enc)), ", G)")
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    v_cond = R.bin("+", R.bin("+", v_cond, " and "), R.get(v_res, R.num("0")))
                end
                do return R.list(v_cond, R.get(v_res, R.num("1"))) end
            end
            if R.bin("==", v_tag, "pwild") then
                do return R.list("true", R.list()) end
            end
            if R.bin("==", v_tag, "pvar") then
                local v_name = R.get(v_pat, R.num("1"))
                local v_prev = R.call(simp_Codegen__seen_find, v_seen, v_name)
                if R.bin("!=", v_prev, "") then
                    do return R.list(R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.eq(", v_val), ", "), v_prev), ")"), R.list()) end
                end
                do local unused = R.call(P["push_back"], v_seen, R.list(v_name, v_val)) end
                do return R.list("true", R.list(R.bin("+", R.bin("+", R.bin("+", "local v_", v_name), " = "), v_val))) end
            end
            if R.bin("==", v_tag, "plit") then
                do return R.list(R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.eq(", v_val), ", "), R.call(simp_Codegen__cg_expr, R.get(v_pat, R.num("1")), v_ctx)), ")"), R.list()) end
            end
            if R.bin("==", v_tag, "pprefix") then
                local v_prefix = R.call(simp_Codegen__cg_expr, R.get(v_pat, R.num("1")), v_ctx)
                local v_res = R.call(simp_Codegen__pat_code, R.get(v_pat, R.num("2")), R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternAfter(", v_val), ", "), v_prefix), ")"), v_seen, v_ctx)
                local v_cond = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternPrefix(", v_val), ", "), v_prefix), ")")
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    v_cond = R.bin("+", R.bin("+", v_cond, " and "), R.get(v_res, R.num("0")))
                end
                do return R.list(v_cond, R.get(v_res, R.num("1"))) end
            end
            if R.bin("==", v_tag, "plist") then
                local v_items = R.get(v_pat, R.num("1"))
                local v_rest = R.get(v_pat, R.num("2"))
                local v_conds = R.list()
                local v_binds = R.list()
                if R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternList(", v_val), ", "), R.call(R["str"], R.call(P["len"], v_items))), ")")) end
                else
                    do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.is(", v_val), ", "), R.call(simp_Codegen__lua_quote, "List")), ", "), R.call(R["str"], R.call(P["len"], v_items))), ")")) end
                end
                do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", "R.patternShape(", v_val), ", false)")) end
                local v_i = R.num("0")
                for _item in R.iter(v_items) do
                    local v_item = _item
                    local v_child = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.get(", v_val), ", "), R.call(R["str"], v_i)), ")")
                    local v_res = R.call(simp_Codegen__pat_code, v_item, v_child, v_seen, v_ctx)
                    if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                        do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                    end
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_binds, v_b) end
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                if R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                    local v_child = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternRest(", v_val), ", "), R.call(R["str"], R.call(P["len"], v_items))), ")")
                    local v_res = R.call(simp_Codegen__pat_code, R.get(v_rest, R.num("0")), v_child, v_seen, v_ctx)
                    if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                        do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                    end
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_binds, v_b) end
                    end
                end
                do return R.list(R.call(P["join"], v_conds, " and "), v_binds) end
            end
            if (R.bin("==", v_tag, "ptag") or R.bin("==", v_tag, "ptuple")) then
                local v_kind = "Tuple"
                local v_is_tag = false
                if R.bin("==", v_tag, "ptag") then
                    v_kind = R.get(v_pat, R.num("1"))
                    v_is_tag = true
                end
                local v_items = R.get(v_pat, R.num("1"))
                if R.bin("==", v_tag, "ptag") then
                    v_items = R.get(v_pat, R.num("2"))
                end
                local v_conds = R.list()
                local v_binds = R.list()
                do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.is(", v_val), ", "), R.call(simp_Codegen__lua_quote, v_kind)), ", "), R.call(R["str"], R.call(P["len"], v_items))), ")")) end
                if v_is_tag then
                    do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", "R.patternShape(", v_val), ", true)")) end
                else
                    do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", "R.patternShape(", v_val), ", false)")) end
                end
                local v_i = R.num("0")
                for _item in R.iter(v_items) do
                    local v_item = _item
                    local v_child = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.get(", v_val), ", "), R.call(R["str"], v_i)), ")")
                    local v_res = R.call(simp_Codegen__pat_code, v_item, v_child, v_seen, v_ctx)
                    if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                        do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                    end
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_binds, v_b) end
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                do return R.list(R.call(P["join"], v_conds, " and "), v_binds) end
            end
            if R.bin("==", v_tag, "pmap") then
                local v_typ = R.get(v_pat, R.num("1"))
                local v_map_keys = R.get(v_pat, R.num("2"))
                local v_pats = R.get(v_pat, R.num("3"))
                local v_conds = R.list()
                local v_binds = R.list()
                do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternMap(", v_val), ", "), R.call(simp_Codegen__lua_quote, v_typ)), ")")) end
                local v_i = R.num("0")
                while R.bin("<", v_i, R.call(P["len"], v_map_keys)) do
                    local v_field = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.get(", v_val), ", "), R.call(simp_Codegen__cg_expr, R.get(v_map_keys, v_i), v_ctx)), ")")
                    do local unused = R.call(P["push_back"], v_conds, R.bin("+", v_field, " ~= nil")) end
                    local v_res = R.call(simp_Codegen__pat_code, R.get(v_pats, v_i), v_field, v_seen, v_ctx)
                    if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                        do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                    end
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_binds, v_b) end
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                do return R.list(R.call(P["join"], v_conds, " and "), v_binds) end
            end
            do return R.list("true", R.list()) end
            do return R.None end
        end
    end
    error("no matching clause for pat_code")
end)
simp_Codegen__cg_clause = R.fn("cg_clause", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "clause", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_clause = R.patternArg(A,K,1, "clause")
            local v_level = R.patternArg(A,K,2, "level")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_params = R.get(v_clause, R.num("0"))
            local v_guard = R.get(v_clause, R.num("2"))
            local v_body = R.get(v_clause, R.num("3"))
            local v_names = R.list()
            for _item in R.iter(v_params) do
                local v_p = _item
                do local unused = R.call(P["push_back"], v_names, R.call(simp_Codegen__pat_arg_name, v_p)) end
            end
            local v_spec = R.bin("+", R.bin("+", "{", R.call(P["join"], v_names, ", ")), "}")
            local v_conds = R.list()
            local v_binds = R.list()
            local v_seen = R.list()
            do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", "R.patternArgs(A,K,", v_spec), ",false,false)")) end
            local v_i = R.num("0")
            for _item in R.iter(v_params) do
                local v_p = _item
                local v_pname = R.call(simp_Codegen__pat_arg_name, v_p)
                local v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternArg(A,K,", R.call(R["str"], v_i)), ", "), v_pname), ")")
                local v_res = R.call(simp_Codegen__pat_code, v_p, v_val, v_seen, v_ctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                end
                for _item in R.iter(R.get(v_res, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_binds, v_b) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            local v_p1 = R.call(simp_Codegen__spaces, v_level)
            local v_p2 = R.call(simp_Codegen__spaces, R.bin("+", v_level, R.num("1")))
            local v_p3 = R.call(simp_Codegen__spaces, R.bin("+", v_level, R.num("2")))
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "do")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, "local G={}")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p2, "if "), R.call(P["join"], v_conds, " and ")), " then")) end
            for _item in R.iter(v_binds) do
                local v_b = _item
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, v_b)) end
            end
            if R.bin(">", R.call(P["len"], v_guard), R.num("0")) then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p3, "if "), R.call(simp_Codegen__cg_expr, R.get(v_guard, R.num("0")), v_ctx)), " then")) end
                do local unused = R.call(simp_Codegen__cg_body, v_lines, v_body, R.bin("+", v_level, R.num("3")), v_ctx) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.call(simp_Codegen__spaces, R.bin("+", v_level, R.num("3"))), "do return R.None end")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, "end")) end
            else
                do local unused = R.call(simp_Codegen__cg_body, v_lines, v_body, R.bin("+", v_level, R.num("2")), v_ctx) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, "do return R.None end")) end
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, "end")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "end")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_clause")
end)
simp_Codegen__cg_wrappers = R.fn("cg_wrappers", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "name", "clause", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_name = R.patternArg(A,K,1, "name")
            local v_clause = R.patternArg(A,K,2, "clause")
            local v_level = R.patternArg(A,K,3, "level")
            local v_ctx = R.patternArg(A,K,4, "ctx")
            local v_params = R.get(v_clause, R.num("0"))
            local v_defaults = R.get(v_clause, R.num("1"))
            local v_n = R.call(P["len"], v_params)
            local v_first = R.neg(R.num("1"))
            local v_i = R.num("0")
            while R.bin("<", v_i, v_n) do
                if (R.bin(">", R.call(P["len"], R.get(v_defaults, v_i)), R.num("0")) and R.bin("<", v_first, R.num("0"))) then
                    v_first = v_i
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if R.bin("<", v_first, R.num("0")) then
                do return R.None end
            end
            local v_k = v_first
            while R.bin("<", v_k, v_n) do
                local v_names = R.list()
                local v_idx = R.num("0")
                while R.bin("<", v_idx, v_k) do
                    do local unused = R.call(P["push_back"], v_names, R.call(simp_Codegen__pat_arg_name, R.get(v_params, v_idx))) end
                    v_idx = R.bin("+", v_idx, R.num("1"))
                end
                local v_spec = R.bin("+", R.bin("+", "{", R.call(P["join"], v_names, ", ")), "}")
                local v_conds = R.list()
                local v_binds = R.list()
                local v_seen = R.list()
                do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", "R.patternArgs(A,K,", v_spec), ",false,false)")) end
                v_idx = R.num("0")
                while R.bin("<", v_idx, v_k) do
                    local v_pname = R.call(simp_Codegen__pat_arg_name, R.get(v_params, v_idx))
                    local v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternArg(A,K,", R.call(R["str"], v_idx)), ", "), v_pname), ")")
                    local v_res = R.call(simp_Codegen__pat_code, R.get(v_params, v_idx), v_val, v_seen, v_ctx)
                    if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                        do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                    end
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_binds, v_b) end
                    end
                    v_idx = R.bin("+", v_idx, R.num("1"))
                end
                local v_p1 = R.call(simp_Codegen__spaces, v_level)
                local v_p2 = R.call(simp_Codegen__spaces, R.bin("+", v_level, R.num("1")))
                local v_p3 = R.call(simp_Codegen__spaces, R.bin("+", v_level, R.num("2")))
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "do")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, "local G={}")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p2, "if "), R.call(P["join"], v_conds, " and ")), " then")) end
                for _item in R.iter(v_binds) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, v_b)) end
                end
                local v_args = R.list()
                v_idx = R.num("0")
                while R.bin("<", v_idx, v_k) do
                    local v_pname = R.call(simp_Codegen__pat_arg_name, R.get(v_params, v_idx))
                    do local unused = R.call(P["push_back"], v_args, R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternArg(A,K,", R.call(R["str"], v_idx)), ", "), v_pname), ")")) end
                    v_idx = R.bin("+", v_idx, R.num("1"))
                end
                local v_j = v_k
                while R.bin("<", v_j, v_n) do
                    local v_pat = R.call(simp_Codegen__unwrap_pattern, R.get(v_params, v_j))
                    if R.bin("!=", R.get(v_pat, R.num("0")), "pvar") then
                        do local unused = R.call(simp_Parser__fail, "default parameter must be a simple name") end
                    end
                    local v_pname2 = R.get(v_pat, R.num("1"))
                    local v_val2 = R.call(simp_Codegen__cg_expr, R.get(R.get(v_defaults, v_j), R.num("0")), v_ctx)
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_p3, "local v_"), v_pname2), " = "), v_val2)) end
                    do local unused = R.call(P["push_back"], v_args, R.bin("+", "v_", v_pname2)) end
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                local v_call = R.bin("+", "R.call(", v_name)
                if R.bin(">", R.call(P["len"], v_args), R.num("0")) then
                    v_call = R.bin("+", R.bin("+", v_call, ", "), R.call(P["join"], v_args, ", "))
                end
                v_call = R.bin("+", v_call, ")")
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p3, "do return "), v_call), " end")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, "end")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "end")) end
                v_k = R.bin("+", v_k, R.num("1"))
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_wrappers")
end)
simp_Codegen__collect_aliases = R.fn("collect_aliases", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_aliases = R.list()
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "typedef") then
                    do local unused = R.call(P["push_back"], v_aliases, R.list(R.get(v_st, R.num("1")), R.get(v_st, R.num("2")), R.call(simp_Types__normalize_type_tokens, R.get(v_st, R.num("3"))))) end
                end
            end
            do return v_aliases end
            do return R.None end
        end
    end
    error("no matching clause for collect_aliases")
end)
simp_Codegen__clause_ctx = R.fn("clause_ctx", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "clause"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_clause = R.patternArg(A,K,1, "clause")
            local v_extra = R.list()
            for _item in R.iter(R.get(v_clause, R.num("0"))) do
                local v_p = _item
                do local unused = R.call(simp_Codegen__collect_pat_locals, v_p, v_extra) end
            end
            for _item in R.iter(R.get(v_clause, R.num("1"))) do
                local v_d = _item
                if R.bin(">", R.call(P["len"], v_d), R.num("0")) then
                    do local unused = R.call(simp_Codegen__collect_expr_locals, R.get(v_d, R.num("0")), v_extra) end
                end
            end
            do local unused = R.call(simp_Codegen__collect_stmt_locals, R.get(v_clause, R.num("3")), v_extra) end
            local v_cctx = R.call(simp_Codegen__child_ctx, v_ctx, v_extra)
            if R.bin(">", R.call(P["len"], v_clause), R.num("5")) then
                R.set(v_cctx, R.num("7"), R.get(v_clause, R.num("5")))
            else
                R.set(v_cctx, R.num("7"), R.list())
            end
            if R.bin(">", R.call(P["len"], v_clause), R.num("4")) then
                R.set(v_cctx, R.num("8"), R.get(v_clause, R.num("4")))
            else
                R.set(v_cctx, R.num("8"), R.list())
            end
            do return v_cctx end
            do return R.None end
        end
    end
    error("no matching clause for clause_ctx")
end)
simp_Codegen__cg_fun = R.fn("cg_fun", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "node", "prefix", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_node = R.patternArg(A,K,1, "node")
            local v_prefix = R.patternArg(A,K,2, "prefix")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_name = R.get(v_node, R.num("1"))
            local v_clauses = R.get(v_node, R.num("2"))
            local v_full = R.bin("+", v_prefix, v_name)
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_full, " = R.fn("), R.call(simp_Codegen__lua_quote, v_name)), ", function(...) local A,K=R.args(...)")) end
            for _item in R.iter(v_clauses) do
                local v_cl = _item
                local v_cctx = R.call(simp_Codegen__clause_ctx, v_ctx, v_cl)
                do local unused = R.call(simp_Codegen__cg_clause, v_lines, v_cl, R.num("1"), v_cctx) end
            end
            for _item in R.iter(v_clauses) do
                local v_cl = _item
                local v_cctx = R.call(simp_Codegen__clause_ctx, v_ctx, v_cl)
                do local unused = R.call(simp_Codegen__cg_wrappers, v_lines, v_full, v_cl, R.num("1"), v_cctx) end
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    error(", R.call(simp_Codegen__lua_quote, R.bin("+", "no matching clause for ", v_name))), ")")) end
            do local unused = R.call(P["push_back"], v_lines, "end)") end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_fun")
end)
simp_Codegen__gen_program = R.fn("gen_program", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "ctx"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            R.set(v_ctx, R.num("0"), R.list())
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "fun") then
                    do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("0")), R.get(v_st, R.num("1"))) end
                end
            end
            local v_lines = R.list()
            local v_predecl = R.list()
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if (R.bin("==", R.get(v_st, R.num("0")), "decl") or R.bin("==", R.get(v_st, R.num("0")), "decl_typed")) then
                    do local unused = R.call(simp_Codegen__add_local_name, v_predecl, R.get(v_st, R.num("1"))) end
                elseif R.bin("==", R.get(v_st, R.num("0")), "destructure") then
                    do local unused = R.call(simp_Codegen__collect_pat_locals, R.get(v_st, R.num("1")), v_predecl) end
                end
            end
            for _item in R.iter(v_predecl) do
                local v_name = _item
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", "local v_", v_name)) end
            end
            for _item in R.iter(R.get(v_ctx, R.num("3"))) do
                local v_unit = _item
                local v_root = R.get(v_unit, R.num("0"))
                local v_mstmts = R.get(v_unit, R.num("1"))
                R.set(v_ctx, R.num("4"), R.list())
                R.set(v_ctx, R.num("5"), R.list())
                R.set(v_ctx, R.num("7"), R.list())
                R.set(v_ctx, R.num("8"), R.list())
                R.set(v_ctx, R.num("9"), R.call(simp_Codegen__collect_aliases, v_mstmts))
                do local unused = R.call(simp_Codegen__collect_stmt_locals, v_mstmts, R.get(v_ctx, R.num("5"))) end
                for _item in R.iter(v_mstmts) do
                    local v_st = _item
                    if R.bin("==", R.get(v_st, R.num("0")), "fun") then
                        do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("4")), R.list(R.get(v_st, R.num("1")), R.bin("+", R.bin("+", R.bin("+", "simp_", v_root), "__"), R.get(v_st, R.num("1"))))) end
                    end
                end
                for _item in R.iter(v_mstmts) do
                    local v_st = _item
                    if R.bin("==", R.get(v_st, R.num("0")), "fun") then
                        do local unused = R.call(simp_Codegen__cg_fun, v_lines, v_st, R.bin("+", R.bin("+", "simp_", v_root), "__"), v_ctx) end
                    end
                end
                R.set(v_ctx, R.num("4"), R.list())
            end
            R.set(v_ctx, R.num("4"), R.list())
            R.set(v_ctx, R.num("5"), R.list())
            R.set(v_ctx, R.num("7"), R.list())
            R.set(v_ctx, R.num("8"), R.list())
            R.set(v_ctx, R.num("9"), R.call(simp_Codegen__collect_aliases, v_stmts))
            do local unused = R.call(simp_Codegen__collect_stmt_locals, v_stmts, R.get(v_ctx, R.num("5"))) end
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "fun") then
                    do local unused = R.call(simp_Codegen__cg_fun, v_lines, v_st, "simp_", v_ctx) end
                else
                    do local unused = R.call(simp_Codegen__cg_stmt, v_lines, v_st, R.num("0"), v_ctx) end
                end
            end
            do return R.call(P["join"], v_lines, "\n") end
            do return R.None end
        end
    end
    error("no matching clause for gen_program")
end)
simp_Types__in_type_list = R.fn("in_type_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "want"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_want = R.patternArg(A,K,1, "want")
            for _item in R.iter(v_items) do
                local v_item = _item
                if R.bin("==", v_item, v_want) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for in_type_list")
end)
simp_Types__type_starts_quote = R.fn("type_starts_quote", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            do return (R.bin(">", R.call(P["len"], v_s), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("1"), R.num("1")), "'")) end
            do return R.None end
        end
    end
    error("no matching clause for type_starts_quote")
end)
simp_Types__type_text_slice = R.fn("type_text_slice", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "start", "stop"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_start = R.patternArg(A,K,1, "start")
            local v_stop = R.patternArg(A,K,2, "stop")
            local v_out = R.list()
            local v_i = v_start
            while (R.bin("<", v_i, v_stop) and R.bin("<", v_i, R.call(P["len"], v_items))) do
                do local unused = R.call(P["push_back"], v_out, R.get(v_items, v_i)) end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for type_text_slice")
end)
simp_Types__normalize_type_tokens = R.fn("normalize_type_tokens", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_out = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_tokens)) do
                local v_tok = R.get(v_tokens, v_i)
                if ((R.bin("==", v_tok, "'") and R.bin("<", R.bin("+", v_i, R.num("1")), R.call(P["len"], v_tokens))) and R.bin("!=", R.get(v_tokens, R.bin("+", v_i, R.num("1"))), "(")) then
                    do local unused = R.call(P["push_back"], v_out, R.bin("+", "'", R.get(v_tokens, R.bin("+", v_i, R.num("1"))))) end
                    v_i = R.bin("+", v_i, R.num("2"))
                else
                    do local unused = R.call(P["push_back"], v_out, v_tok) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for normalize_type_tokens")
end)
simp_Types__find_type_alias = R.fn("find_type_alias", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"aliases", "name"},false,false) then
            local v_aliases = R.patternArg(A,K,0, "aliases")
            local v_name = R.patternArg(A,K,1, "name")
            for _item in R.iter(v_aliases) do
                local v_alias = _item
                if R.bin("==", R.get(v_alias, R.num("0")), v_name) then
                    do return v_alias end
                end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for find_type_alias")
end)
simp_Types__alias_param_index = R.fn("alias_param_index", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"params", "tok"},false,false) then
            local v_params = R.patternArg(A,K,0, "params")
            local v_tok = R.patternArg(A,K,1, "tok")
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_params)) do
                if R.bin("==", R.get(v_params, v_i), v_tok) then
                    do return v_i end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.neg(R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for alias_param_index")
end)
simp_Types__type_quote_arg = R.fn("type_quote_arg", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"body"},false,false) then
            local v_body = R.patternArg(A,K,0, "body")
            if R.bin("==", R.call(P["len"], v_body), R.num("0")) then
                do return R.list() end
            end
            local v_compound = false
            local v_depth = R.num("0")
            for _item in R.iter(v_body) do
                local v_tok = _item
                if (R.bin("==", v_tok, "(") or R.bin("==", v_tok, "[")) then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                elseif (R.bin("==", v_tok, ")") or R.bin("==", v_tok, "]")) then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                elseif (R.bin("==", v_tok, "|") and R.bin("==", v_depth, R.num("0"))) then
                    v_compound = true
                end
            end
            if (v_compound or R.bin("==", R.get(v_body, R.num("0")), "(")) then
                local v_out = R.list("'", "(")
                for _item in R.iter(v_body) do
                    local v_tok = _item
                    do local unused = R.call(P["push_back"], v_out, v_tok) end
                end
                do local unused = R.call(P["push_back"], v_out, ")") end
                do return v_out end
            end
            if R.call(simp_Types__type_starts_quote, R.get(v_body, R.num("0"))) then
                do return v_body end
            end
            local v_out = R.list(R.bin("+", "'", R.get(v_body, R.num("0"))))
            local v_i = R.num("1")
            while R.bin("<", v_i, R.call(P["len"], v_body)) do
                do local unused = R.call(P["push_back"], v_out, R.get(v_body, v_i)) end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for type_quote_arg")
end)
simp_Types__type_group_end = R.fn("type_group_end", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens", "open_at"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_open_at = R.patternArg(A,K,1, "open_at")
            local v_depth = R.num("0")
            local v_i = v_open_at
            while R.bin("<", v_i, R.call(P["len"], v_tokens)) do
                if R.bin("==", R.get(v_tokens, v_i), "(") then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                elseif R.bin("==", R.get(v_tokens, v_i), ")") then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                    if R.bin("==", v_depth, R.num("0")) then
                        do return v_i end
                    end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.bin("-", R.call(P["len"], v_tokens), R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for type_group_end")
end)
simp_Types__expand_type_tokens = R.fn("expand_type_tokens", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens", "aliases", "vars", "depth"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_aliases = R.patternArg(A,K,1, "aliases")
            local v_vars = R.patternArg(A,K,2, "vars")
            local v_depth = R.patternArg(A,K,3, "depth")
            if (R.bin(">", v_depth, R.num("32")) or R.bin("==", R.call(P["len"], v_aliases), R.num("0"))) then
                do return v_tokens end
            end
            local v_out = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_tokens)) do
                local v_tok = R.get(v_tokens, v_i)
                if ((R.bin("==", v_tok, "'") and R.bin("<", R.bin("+", v_i, R.num("1")), R.call(P["len"], v_tokens))) and R.bin("==", R.get(v_tokens, R.bin("+", v_i, R.num("1"))), "(")) then
                    local v_end_at = R.call(simp_Types__type_group_end, v_tokens, R.bin("+", v_i, R.num("1")))
                    local v_inner = R.call(simp_Types__type_text_slice, v_tokens, R.bin("+", v_i, R.num("2")), v_end_at)
                    do local unused = R.call(P["push_back"], v_out, "'") end
                    do local unused = R.call(P["push_back"], v_out, "(") end
                    for _item in R.iter(R.call(simp_Types__expand_type_tokens, v_inner, v_aliases, v_vars, R.bin("+", v_depth, R.num("1")))) do
                        local v_x = _item
                        do local unused = R.call(P["push_back"], v_out, v_x) end
                    end
                    do local unused = R.call(P["push_back"], v_out, ")") end
                    v_i = R.bin("+", v_end_at, R.num("1"))
                elseif (R.call(simp_Types__type_starts_quote, v_tok) and R.bin(">", R.call(P["len"], v_tok), R.num("1"))) then
                    local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_tok, R.num("2"), R.call(P["len"], v_tok))
                    local v_alias = R.list()
                    if (not R.call(simp_Types__in_type_list, v_vars, v_name)) then
                        v_alias = R.call(simp_Types__find_type_alias, v_aliases, v_name)
                    end
                    if (R.bin(">", R.call(P["len"], v_alias), R.num("0")) and R.bin("==", R.call(P["len"], R.get(v_alias, R.num("1"))), R.num("0"))) then
                        local v_body = R.call(simp_Types__expand_type_tokens, R.get(v_alias, R.num("2")), v_aliases, v_vars, R.bin("+", v_depth, R.num("1")))
                        for _item in R.iter(R.call(simp_Types__type_quote_arg, v_body)) do
                            local v_x = _item
                            do local unused = R.call(P["push_back"], v_out, v_x) end
                        end
                        v_i = R.bin("+", v_i, R.num("1"))
                    else
                        do local unused = R.call(P["push_back"], v_out, v_tok) end
                        v_i = R.bin("+", v_i, R.num("1"))
                    end
                else
                    local v_alias = R.call(simp_Types__find_type_alias, v_aliases, v_tok)
                    if R.bin("==", R.call(P["len"], v_alias), R.num("0")) then
                        do local unused = R.call(P["push_back"], v_out, v_tok) end
                        v_i = R.bin("+", v_i, R.num("1"))
                    elseif R.bin("==", R.call(P["len"], R.get(v_alias, R.num("1"))), R.num("0")) then
                        for _item in R.iter(R.call(simp_Types__expand_type_tokens, R.get(v_alias, R.num("2")), v_aliases, v_vars, R.bin("+", v_depth, R.num("1")))) do
                            local v_x = _item
                            do local unused = R.call(P["push_back"], v_out, v_x) end
                        end
                        v_i = R.bin("+", v_i, R.num("1"))
                    else
                        local v_need_args = R.call(P["len"], R.get(v_alias, R.num("1")))
                        local v_args = R.list()
                        local v_j = R.bin("+", v_i, R.num("1"))
                        while (R.bin("<", R.call(P["len"], v_args), v_need_args) and R.bin("<", v_j, R.call(P["len"], v_tokens))) do
                            if ((R.bin("==", R.get(v_tokens, v_j), "'") and R.bin("<", R.bin("+", v_j, R.num("1")), R.call(P["len"], v_tokens))) and R.bin("==", R.get(v_tokens, R.bin("+", v_j, R.num("1"))), "(")) then
                                local v_close_at = R.call(simp_Types__type_group_end, v_tokens, R.bin("+", v_j, R.num("1")))
                                do local unused = R.call(P["push_back"], v_args, R.call(simp_Types__type_text_slice, v_tokens, v_j, R.bin("+", v_close_at, R.num("1")))) end
                                v_j = R.bin("+", v_close_at, R.num("1"))
                            else
                                do local unused = R.call(P["push_back"], v_args, R.list(R.get(v_tokens, v_j))) end
                                v_j = R.bin("+", v_j, R.num("1"))
                            end
                        end
                        if R.bin("==", R.call(P["len"], v_args), v_need_args) then
                            local v_body = R.list()
                            for _item in R.iter(R.get(v_alias, R.num("2"))) do
                                local v_b = _item
                                local v_idx = R.call(simp_Types__alias_param_index, R.get(v_alias, R.num("1")), v_b)
                                if R.bin(">=", v_idx, R.num("0")) then
                                    for _item in R.iter(R.call(simp_Types__expand_type_tokens, R.get(v_args, v_idx), v_aliases, v_vars, R.bin("+", v_depth, R.num("1")))) do
                                        local v_x = _item
                                        do local unused = R.call(P["push_back"], v_body, v_x) end
                                    end
                                else
                                    do local unused = R.call(P["push_back"], v_body, v_b) end
                                end
                            end
                            for _item in R.iter(R.call(simp_Types__expand_type_tokens, v_body, v_aliases, v_vars, R.bin("+", v_depth, R.num("1")))) do
                                local v_x = _item
                                do local unused = R.call(P["push_back"], v_out, v_x) end
                            end
                            v_i = v_j
                        else
                            do local unused = R.call(P["push_back"], v_out, v_tok) end
                            v_i = R.bin("+", v_i, R.num("1"))
                        end
                    end
                end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for expand_type_tokens")
end)
simp_Types__ts_peek = R.fn("ts_peek", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ts"},false,false) then
            local v_ts = R.patternArg(A,K,0, "ts")
            local v_toks = R.get(v_ts, R.num("0"))
            local v_p = R.get(v_ts, R.num("1"))
            if R.bin("<", v_p, R.call(P["len"], v_toks)) then
                do return R.get(v_toks, v_p) end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for ts_peek")
end)
simp_Types__ts_next = R.fn("ts_next", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ts"},false,false) then
            local v_ts = R.patternArg(A,K,0, "ts")
            local v_tok = R.call(simp_Types__ts_peek, v_ts)
            R.set(v_ts, R.num("1"), R.bin("+", R.get(v_ts, R.num("1")), R.num("1")))
            do return v_tok end
            do return R.None end
        end
    end
    error("no matching clause for ts_next")
end)
simp_Types__parse_type_union = R.fn("parse_type_union", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ts"},false,false) then
            local v_ts = R.patternArg(A,K,0, "ts")
            local v_parts = R.list(R.call(simp_Types__parse_type_from, v_ts, R.call(simp_Types__ts_next, v_ts)))
            while R.bin("==", R.call(simp_Types__ts_peek, v_ts), "|") do
                do local unused = R.call(simp_Types__ts_next, v_ts) end
                do local unused = R.call(P["push_back"], v_parts, R.call(simp_Types__parse_type_from, v_ts, R.call(simp_Types__ts_next, v_ts))) end
            end
            if R.bin("==", R.call(P["len"], v_parts), R.num("1")) then
                do return R.get(v_parts, R.num("0")) end
            end
            do return R.list("type", "|", v_parts, R.list()) end
            do return R.None end
        end
    end
    error("no matching clause for parse_type_union")
end)
simp_Types__parse_type_from = R.fn("parse_type_from", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ts", "first"},false,false) then
            local v_ts = R.patternArg(A,K,0, "ts")
            local v_first = R.patternArg(A,K,1, "first")
            local v_args = R.list()
            local v_map_keys = R.list()
            local v_unary = (((R.bin("==", v_first, "List") or R.bin("==", v_first, "Option")) or R.bin("==", v_first, "Iterable")) or R.bin("==", v_first, "Iterator"))
            while R.call(simp_Types__type_starts_quote, R.call(simp_Types__ts_peek, v_ts)) do
                local v_a = R.call(simp_Types__ts_next, v_ts)
                local v_child = R.list()
                if (R.bin("==", v_a, "'") and R.bin("==", R.call(simp_Types__ts_peek, v_ts), "(")) then
                    do local unused = R.call(simp_Types__ts_next, v_ts) end
                    v_child = R.call(simp_Types__parse_type_union, v_ts)
                    if R.bin("==", R.call(simp_Types__ts_peek, v_ts), ")") then
                        do local unused = R.call(simp_Types__ts_next, v_ts) end
                    end
                elseif v_unary then
                    v_child = R.call(simp_Types__parse_type_from, v_ts, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_a, R.num("2"), R.call(P["len"], v_a)))
                else
                    v_child = R.list("type", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_a, R.num("2"), R.call(P["len"], v_a)), R.list(), R.list())
                end
                do local unused = R.call(P["push_back"], v_args, v_child) end
                if v_unary then
                    do break end
                end
            end
            if R.bin("==", R.call(simp_Types__ts_peek, v_ts), "%") then
                do local unused = R.call(simp_Types__ts_next, v_ts) end
                if R.bin("==", R.call(simp_Types__ts_peek, v_ts), "{") then
                    do local unused = R.call(simp_Types__ts_next, v_ts) end
                end
                while (R.bin("!=", R.call(simp_Types__ts_peek, v_ts), "}") and R.bin("!=", R.call(simp_Types__ts_peek, v_ts), "")) do
                    do local unused = R.call(P["push_back"], v_map_keys, R.call(simp_Types__ts_next, v_ts)) end
                    if R.bin("==", R.call(simp_Types__ts_peek, v_ts), ",") then
                        do local unused = R.call(simp_Types__ts_next, v_ts) end
                    end
                end
                if R.bin("==", R.call(simp_Types__ts_peek, v_ts), "}") then
                    do local unused = R.call(simp_Types__ts_next, v_ts) end
                end
            end
            if R.bin("==", R.call(simp_Types__ts_peek, v_ts), "?") then
                do local unused = R.call(simp_Types__ts_next, v_ts) end
                v_first = R.bin("+", v_first, "?")
            end
            do return R.list("type", v_first, v_args, v_map_keys) end
            do return R.None end
        end
    end
    error("no matching clause for parse_type_from")
end)
simp_Types__hex_digit = R.fn("hex_digit", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"n"},false,false) then
            local v_n = R.patternArg(A,K,0, "n")
            do return R.dot(R.field(R["Lua"], "string"), "sub", v_sub, "0123456789abcdef", R.bin("+", v_n, R.num("1")), R.bin("+", v_n, R.num("1"))) end
            do return R.None end
        end
    end
    error("no matching clause for hex_digit")
end)
simp_Types__encode_map_key = R.fn("encode_map_key", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"k"},false,false) then
            local v_k = R.patternArg(A,K,0, "k")
            if R.bin("!=", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_k, R.num("1"), R.num("1")), "\"") then
                do return v_k end
            end
            local v_out = "s"
            local v_i = R.num("2")
            local v_last = R.bin("-", R.call(P["len"], v_k), R.num("1"))
            while R.bin("<=", v_i, v_last) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_k, v_i)
                if (R.bin("==", v_c, R.num("92")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_last)) then
                    v_i = R.bin("+", v_i, R.num("1"))
                    v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_k, v_i)
                    if R.bin("==", v_c, R.num("110")) then
                        v_c = R.num("10")
                    elseif R.bin("==", v_c, R.num("116")) then
                        v_c = R.num("9")
                    elseif R.bin("==", v_c, R.num("114")) then
                        v_c = R.num("13")
                    end
                end
                local v_hi = R.num("0")
                local v_lo = v_c
                while R.bin(">=", v_lo, R.num("16")) do
                    v_lo = R.bin("-", v_lo, R.num("16"))
                    v_hi = R.bin("+", v_hi, R.num("1"))
                end
                v_out = R.bin("+", R.bin("+", v_out, R.call(simp_Types__hex_digit, v_hi)), R.call(simp_Types__hex_digit, v_lo))
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for encode_map_key")
end)
simp_Types__encode_type_node = R.fn("encode_type_node", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "vars", "is_arg"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_vars = R.patternArg(A,K,1, "vars")
            local v_is_arg = R.patternArg(A,K,2, "is_arg")
            local v_name = R.get(v_node, R.num("1"))
            if (v_is_arg and R.call(simp_Types__in_type_list, v_vars, R.bin("+", "'", v_name))) then
                do return R.bin("+", "'", v_name) end
            end
            local v_args = R.get(v_node, R.num("2"))
            local v_map_keys = R.get(v_node, R.num("3"))
            if R.bin(">", R.call(P["len"], v_map_keys), R.num("0")) then
                local v_parts = R.list()
                for _item in R.iter(v_map_keys) do
                    local v_k = _item
                    do local unused = R.call(P["push_back"], v_parts, R.call(simp_Types__encode_map_key, v_k)) end
                end
                do return R.bin("+", R.bin("+", R.bin("+", v_name, "%{"), R.call(P["join"], v_parts, ",")), "}") end
            end
            if R.bin("==", R.call(P["len"], v_args), R.num("0")) then
                do return v_name end
            end
            local v_parts = R.list()
            for _item in R.iter(v_args) do
                local v_child = _item
                do local unused = R.call(P["push_back"], v_parts, R.call(simp_Types__encode_type_node, v_child, v_vars, true)) end
            end
            if R.bin("==", v_name, "|") then
                do return R.call(P["join"], v_parts, "|") end
            end
            do return R.bin("+", R.bin("+", R.bin("+", v_name, "["), R.call(P["join"], v_parts, ",")), "]") end
            do return R.None end
        end
    end
    error("no matching clause for encode_type_node")
end)
simp_Types__type_tokens = R.fn("type_tokens", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens", "aliases", "vars"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_aliases = R.patternArg(A,K,1, "aliases")
            local v_vars = R.patternArg(A,K,2, "vars")
            local v_norm = R.call(simp_Types__normalize_type_tokens, v_tokens)
            do return R.call(simp_Types__expand_type_tokens, v_norm, v_aliases, v_vars, R.num("0")) end
            do return R.None end
        end
    end
    error("no matching clause for type_tokens")
end)
simp_Types__type_encode = R.fn("type_encode", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens", "aliases", "vars"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_aliases = R.patternArg(A,K,1, "aliases")
            local v_vars = R.patternArg(A,K,2, "vars")
            local v_expanded = R.call(simp_Types__type_tokens, v_tokens, v_aliases, v_vars)
            if R.bin("==", R.call(P["len"], v_expanded), R.num("0")) then
                do return "" end
            end
            local v_ts = R.list(v_expanded, R.num("0"))
            local v_node = R.call(simp_Types__parse_type_union, v_ts)
            do return R.call(simp_Types__encode_type_node, v_node, v_vars, false) end
            do return R.None end
        end
    end
    error("no matching clause for type_encode")
end)
simp_Types__type_display = R.fn("type_display", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens", "aliases", "vars"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_aliases = R.patternArg(A,K,1, "aliases")
            local v_vars = R.patternArg(A,K,2, "vars")
            local v_expanded = R.call(simp_Types__type_tokens, v_tokens, v_aliases, v_vars)
            do return R.call(P["join"], v_expanded, "") end
            do return R.None end
        end
    end
    error("no matching clause for type_display")
end)
simp_Runtime__runtime_bundle = R.fn("runtime_bundle", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "local R = {}\ndo\nlocal unpack = table.unpack or unpack\nlocal function pack(...) return {n = select('#', ...), ...} end\nlocal atoms = {}\nfunction R.atom(name)\n    if not atoms[name] then atoms[name] = {kind='Atom', name=name} end\n    return atoms[name]\nend\nfunction R.list(...) return {kind='List', ...} end\nfunction R.tuple(...) return {kind='Tuple', ...} end\nR.None = {kind='None', tag=true}\nfunction R.tag(name, ...)\n    if name == 'None' and select('#', ...) == 0 then return R.None end\n    return {kind=name, tag=true, ...}\nend\nfunction R.Ok(...) return R.tag('Ok', ...) end\nfunction R.Err(...) return R.tag('Err', ...) end\nfunction R.Some(...) return R.tag('Some', ...) end\n\n-- Numeric hooks are installed by the next chunk, not at runtime initialization.\nlocal function numeric(v) return R.numeric and R.numeric(v) or type(v)=='number' end\nlocal function less(a,b)\n    if R.compare and numeric(a) and numeric(b) then return R.compare(a,b)<0 end\n    return a<b\nend\nlocal function add(a,b)\n    if R.arith and numeric(a) and numeric(b) then return R.arith('+',a,b) end\n    return a+b\nend\nlocal function key(k)\n    if numeric(k) then return 'n' .. (R.numberKey and R.numberKey(k) or tostring(k)) end\n    if type(k)=='string' then return 's' .. k end\n    return k\nend\nlocal function index(i)\n    if type(i) ~= 'number' and numeric(i) then i = tonumber(R.numberKey(i)) end\n    assert(type(i)=='number' and i >= 0 and i % 1 == 0, 'expected nonnegative integer index')\n    return i\nend\n-- Keep index arithmetic separate: clx otherwise evaluates it for nonnumeric map keys.\nfunction R.offset(k) return index(k)+1 end\nfunction R.map(name, flat)\n    if type(name) ~= 'string' then return R.transform(name, flat) end\n    local m = {kind=name=='' and 'Map' or name, entries={}, order={}}\n    assert(#flat % 2 == 0, 'expected key/value pairs')\n    for i=1,#flat,2 do R.set(m, flat[i], flat[i+1]) end\n    return m\nend\nfunction R.get(o, k)\n    if type(o)=='string' then\n        local i = R.offset(k)\n        if i <= #o then return o:sub(i,i) end\n        return nil\n    end\n    if o.entries then\n        local e = o.entries[key(k)]\n        if e then return e.value end\n        return nil\n    end\n    if numeric(k) then return o[R.offset(k)] end\n    return o[k]\nend\nfunction R.set(o, k, v)\n    assert(v ~= nil, 'use None instead of nil')\n    if o.entries then\n        local id = key(k)\n        local e = o.entries[id]\n        if not e then\n            e = {key=k}\n            o.entries[id], o.order[#o.order+1] = e, e\n        end\n        e.value = v\n    else\n        local i = R.offset(k)\n        assert(o.kind=='List' and i <= #o, 'invalid list assignment')\n        o[i] = v\n    end\n    return v\nend\nfunction R.len(o) return type(o)=='table' and o.order and #o.order or #o end\nR.size = R.len\nfunction R.empty(o) return R.len(o)==0 end\nfunction R.is(o, kind, n)\n    return type(o)=='table' and o.kind==kind and (n==nil or R.len(o)==n)\nend\nlocal function equal(a,b,seen)\n    if rawequal(a,b) then return true end\n    if numeric(a) or numeric(b) then return numeric(a) and numeric(b) and key(a)==key(b) end\n    if type(a)~='table' or type(b)~='table' or not a.kind or a.kind~=b.kind then return false end\n    if a.tag~=b.tag or (not a.entries)~=(not b.entries) then return false end\n    if not (a.entries or a.tag or a.kind=='List' or a.kind=='Tuple') then return false end\n    if R.len(a)~=R.len(b) then return false end\n    if seen[a] and seen[a][b] then return true end\n    seen[a] = seen[a] or {}\n    seen[a][b] = true\n    if a.entries then\n        for id,e in pairs(a.entries) do\n            if not b.entries[id] or not equal(e.value,b.entries[id].value,seen) then return false end\n        end\n    else\n        for i=1,#a do if not equal(a[i],b[i],seen) then return false end end\n    end\n    return true\nend\nfunction R.eq(a,b) return equal(a,b,{}) end\nlocal function render(v,active)\n    if numeric(v) then return R.numberKey(v) end\n    if type(v)~='table' or not v.kind then return tostring(v) end\n    if active[v] then return '...' end\n    active[v] = true\n    local parts, left, right = {}, '(', ')'\n    if v.entries then\n        left, right = (v.kind=='Map' and '' or v.kind)..'{', '}'\n        for i,e in ipairs(v.order) do parts[i]=render(e.key,active)..': '..render(e.value,active) end\n    else\n        if v.tag then\n            left = v.kind..'('\n            if #v==0 then left,right=v.kind,'' end\n        elseif v.kind=='List' then left,right='[',']'\n        elseif v.kind=='Atom' then left,right='@'..v.name,''\n        elseif v.kind~='Tuple' then left,right='<'..v.kind..'>','' end\n        for i=1,#v do parts[i]=render(v[i],active) end\n    end\n    active[v]=nil\n    return left..table.concat(parts,', ')..right\nend\nfunction R.str(v) return render(v,{}) end\nfunction R.print(...)\n    local out = {}\n    for i=1,select('#',...) do out[i]=R.str(select(i,...)) end\n    print(table.concat(out,' '))\nend\n\nlocal tasks,current={},nil\nfunction R.generator(fn)\n    -- Capture a stable frame, not a parameter slot reused by clx on suspension.\n    local state={fn=fn}\n    local co = coroutine.create(function() state.fn(coroutine.yield) end)\n    return {kind='Generator', nextValue=function()\n        if coroutine.status(co)=='dead' then return nil end\n        while true do\n            local ok,v = coroutine.resume(co)\n            if not ok then error(v,0) end\n            if coroutine.status(co)=='dead' then return nil end\n            if not (current and current.wait) then return v end\n            -- Forward scheduler suspension through nested generator frames.\n            coroutine.yield()\n        end\n    end}\nend\nfunction R.iter(o)\n    if type(o)=='function' then return o end\n    if type(o)=='string' then return o:gmatch('.') end\n    if o.nextValue then return o.nextValue end\n    local i=0\n    return function()\n        i=i+1\n        if o.entries then\n            local e=o.order[i]\n            if e then return R.tuple(e.key,e.value) end\n            return nil\n        end\n        return o[i]\n    end\nend\nfunction R.enumerate(o,start)\n    return R.generator(function(emit)\n        local i=start or 0\n        for x in R.iter(o) do emit(R.tuple(i,x)); i=i+1 end\n    end)\nend\nfunction R.range(first,last,step)\n    if last==nil then first,last=0,first end\n    step=step or 1\n    assert(not R.eq(step,0),'zero range step')\n    return R.generator(function(emit)\n        local i, up=first,less(0,step)\n        while (up and less(i,last)) or (not up and less(last,i)) do\n            emit(i)\n            i=add(i,step)\n        end\n    end)\nend\nfunction R.collect(o)\n    local a=R.list()\n    for x in R.iter(o) do a[#a+1]=x end\n    return a\nend\nfunction R.transform(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then return R.Some(f(o[1])) end\n    if R.is(o,'Ok',1) then return R.Ok(f(o[1])) end\n    if R.is(o,'Err',1) then return o end\n    local a=R.list()\n    for x in R.iter(o) do R.push_back(a,f(x)) end\n    return a\nend\nfunction R.filter(o,f)\n    if o==R.None then return R.None end\n    if R.is(o,'Some',1) then if f(o[1]) then return o end return R.None end\n    local a=R.list()\n    for x in R.iter(o) do if f(x) then a[#a+1]=x end end\n    return a\nend\nfunction R.reduce(o,f,init)\n    local acc=init\n    for x in R.iter(o) do\n        if acc==nil then acc=x else acc=f(acc,x) end\n    end\n    return acc\nend\nfunction R.fold(o,init,f) return R.reduce(o,f,init) end\nfunction R.for_each(o,f) for x in R.iter(o) do f(x) end end\nR.foreach=R.for_each\nfunction R.any(o,f) for x in R.iter(o) do if f(x) then return true end end return false end\nfunction R.all(o,f) for x in R.iter(o) do if not f(x) then return false end end return true end\nfunction R.sum(o) return R.reduce(o,add,0) end\nfunction R.zip(a,b)\n    if a==R.None or R.is(a,'Some',1) or b==R.None or R.is(b,'Some',1) then\n        if R.is(a,'Some',1) and R.is(b,'Some',1) then return R.Some(R.tuple(a[1],b[1])) end\n        return R.None\n    end\n    local nextB=R.iter(b)\n    local out=R.list()\n    for x in R.iter(a) do\n        local y=nextB()\n        if y==nil then break end\n        out[#out+1]=R.tuple(x,y)\n    end\n    return out\nend\nfunction R.keys(m) return R.transform(m,function(p) return p[1] end) end\nfunction R.values(m) return R.transform(m,function(p) return p[2] end) end\n\n-- Vector capacity is a logical high-water mark; Lua manages physical storage.\nlocal function bound(a,i)\n    i=index(i)\n    assert(i<=#a,'index out of bounds')\n    return i\nend\nfunction R.at(a,i)\n    local v=R.get(a,i)\n    assert(v~=nil,'index out of bounds')\n    return v\nend\nfunction R.front(a) return R.at(a,0) end\nfunction R.back(a) return R.at(a,#a-1) end\nfunction R.capacity(a) return math.max(#a,a.cap or 0) end\nfunction R.reserve(a,n) a.cap=math.max(R.capacity(a),index(n)); return a end\nfunction R.shrink_to_fit(a) a.cap=#a; return a end\nfunction R.insert(a,i,v)\n    assert(v~=nil,'cannot insert nil')\n    table.insert(a,bound(a,i)+1,v)\n    return a\nend\nfunction R.push_back(a,v) return R.insert(a,#a,v) end\nfunction R.push_front(a,v) return R.insert(a,0,v) end\nR.push,R.append,R.emplace_back=R.push_back,R.push_back,R.push_back\nfunction R.remove(a,i)\n    R.reserve(a,#a)\n    R.at(a,i)\n    return table.remove(a,index(i)+1)\nend\nfunction R.pop_back(a) return R.remove(a,#a-1) end\nfunction R.pop_front(a) return R.remove(a,0) end\nR.pop=R.pop_back\nfunction R.erase(a,i,j)\n    if a.entries then\n        local id=key(i)\n        for p,e in ipairs(a.order) do\n            if e==a.entries[id] then table.remove(a.order,p); a.entries[id]=nil; break end\n        end\n        return a\n    end\n    i=bound(a,i)\n    j=bound(a,j or i+1)\n    assert(j>=i,'reversed erase range')\n    R.reserve(a,#a)\n    for p=i+1,#a do a[p]=a[p+j-i] end\n    return a\nend\nfunction R.clear(a)\n    if a.entries then a.entries,a.order={},{}; return a end\n    return R.erase(a,0,#a)\nend\nfunction R.resize(a,n,v)\n    n=index(n)\n    if n<#a then return R.erase(a,n,#a) end\n    if v==nil then v=R.None end\n    for i=#a+1,n do a[i]=v end\n    return a\nend\nfunction R.extend(a,b)\n    if a==b then b=R.collect(b) end\n    for x in R.iter(b) do a[#a+1]=x end\n    return a\nend\nfunction R.assign(a,b,v)\n    if a==b then return a end\n    R.clear(a)\n    if numeric(b) then return R.resize(a,b,v) end\n    return R.extend(a,b)\nend\nfunction R.slice(a,i,j)\n    if type(a)=='string' then\n        local n=#a\n        i=index(i or 0); j=index(j or n)\n        assert(j<=n,'string slice out of bounds')\n        assert(j>=i,'reversed string slice range')\n        return a:sub(i+1,j)\n    end\n    local out=R.list()\n    for p=bound(a,i or 0)+1,bound(a,j or #a) do out[#out+1]=a[p] end\n    return out\nend\nfunction R.swap(a,i,j)\n    if j==nil then\n        local tmp=R.collect(a)\n        R.assign(a,i); R.assign(i,tmp)\n    else\n        local x,y=R.at(a,i),R.at(a,j)\n        R.set(a,i,y); R.set(a,j,x)\n    end\n    return a\nend\nfunction R.reverse(a)\n    for i=1,math.floor(#a/2) do local j=#a-i+1; a[i],a[j]=a[j],a[i] end\n    return a\nend\nfunction R.sort(a,f)\n    if f then table.sort(a,function(x,y) return f(x,y) end) else table.sort(a,less) end\n    return a\nend\nfunction R.sorted(o,f) return R.sort(R.collect(o),f) end\nfunction R.find_if(o,f)\n    local i=0\n    for x in R.iter(o) do if f(x) then return i end; i=i+1 end\n    return -1\nend\nfunction R.find(o,v) return R.find_if(o,function(x) return R.eq(x,v) end) end\nfunction R.contains(o,v)\n    if type(o)=='string' then return type(v)=='string' and o:find(v,1,true)~=nil end\n    if type(o)=='table' and o.entries then return o.entries[key(v)]~=nil end\n    return R.find(o,v)~=-1\nend\nfunction R.count(o,v)\n    local n=0\n    for x in R.iter(o) do if R.eq(x,v) then n=n+1 end end\n    return n\nend\n\n-- FIFO queues with constant-time removal of losing select cases.\nlocal function push(q,node)\n    node.prev,node.owner=q.last,q\n    if q.last then q.last.next=node else q.first=node end\n    q.last=node\nend\nlocal function unlink(node)\n    local q=node.owner\n    if node.prev then node.prev.next=node.next else q.first=node.next end\n    if node.next then node.next.prev=node.prev else q.last=node.prev end\n    node.prev,node.next,node.owner=nil,nil,nil\nend\nlocal function cancel(w)\n    for _,node in ipairs(w) do unlink(node) end\nend\nlocal function register(w,q,i,v)\n    local node={waiter=w,i=i,value=v}\n    w[#w+1]=node\n    push(q,node)\nend\nlocal function wake(node,value,err)\n    local w=node.waiter\n    cancel(w)\n    w.i,w.value,w.err=node.i,value,err\n    if w.task then push(tasks,w.task) end\nend\nlocal function tick()\n    local t=tasks.first\n    unlink(t)\n    current=t\n    local result=pack(coroutine.resume(t.co))\n    current=nil\n    if coroutine.status(t.co)=='dead' then\n        t.result=result\n        while t.joiners.first do wake(t.joiners.first) end\n    elseif not t.wait then push(tasks,t) end\nend\nlocal function park(w)\n    if current then\n        -- Generator frames forward this suspension to the task coroutine.\n        current.wait=w\n        coroutine.yield()\n        current.wait=nil\n    else\n        while not w.i do\n            if not tasks.first then\n                cancel(w)\n                error('cooperative scheduler deadlock')\n            end\n            tick()\n        end\n    end\n    if w.err then error(w.err,0) end\n    return w.i,w.value\nend\nfunction R.spawn(fn,...)\n    local args=pack(...)\n    args.fn=fn\n    local t={kind='Task',joiners={},co=coroutine.create(function() return args.fn(unpack(args,1,args.n)) end)}\n    push(tasks,t)\n    return t\nend\nfunction R.join(t)\n    if not t.result then\n        local w={task=current}\n        register(w,t.joiners,1)\n        park(w)\n    end\n    local r=t.result\n    if not r[1] then error(r[2],0) end\n    return unpack(r,2,r.n)\nend\nfunction R.yield(...)\n    local co,main=coroutine.running()\n    if co and not main then return coroutine.yield(...) end\n    if tasks.first then tick() end\nend\nfunction R.channel(cap)\n    return {kind='Channel',limit=cap and index(cap) or math.huge,head=1,tail=0,queue={},send={},recv={}}\nend\nfunction R.chan(n) return R.channel(n or 0) end\nlocal function buffer(c,v)\n    c.tail=c.tail+1\n    c.queue[c.tail]=v\nend\nlocal function trySend(c,v)\n    assert(not c.closed,'closed channel')\n    if c.recv.first then wake(c.recv.first,v)\n    elseif c.tail-c.head+1<c.limit then buffer(c,v)\n    else return false end\n    return true\nend\nlocal function tryRecv(c)\n    local sender=c.send.first\n    if c.head<=c.tail then\n        local v=c.queue[c.head]\n        c.queue[c.head],c.head=nil,c.head+1\n        -- Reserve the freed slot before another sender can overtake this one.\n        if sender then buffer(c,sender.value); wake(sender) end\n        return true,v\n    end\n    if sender then wake(sender); return true,sender.value end\n    return c.closed,nil\nend\nfunction R.send(c,v)\n    assert(v~=nil,'cannot send nil')\n    if not trySend(c,v) then\n        local w={task=current}\n        register(w,c.send,1,v)\n        park(w)\n    end\nend\nfunction R.recv(c)\n    local ok,v=tryRecv(c)\n    if ok then return v end\n    local w={task=current}\n    register(w,c.recv,1)\n    local _,value=park(w)\n    return value\nend\nR.receive=R.recv\nfunction R.select(cases,hasDefault)\n    for _,case in ipairs(cases) do\n        assert(case[1]=='recv' or case[1]=='send','invalid select operation')\n        assert(case[2].kind=='Channel','expected channel')\n        assert(case[1]~='send' or case[3]~=nil,'cannot send nil')\n    end\n    -- Probe before registering so a select cannot rendezvous with itself.\n    for i,case in ipairs(cases) do\n        if case[1]=='recv' then\n            local ok,v=tryRecv(case[2])\n            if ok then return i,v end\n        elseif trySend(case[2],case[3]) then return i,nil end\n    end\n    if hasDefault then return 0,nil end\n    local w={task=current}\n    for i,case in ipairs(cases) do register(w,case[2][case[1]],i,case[3]) end\n    return park(w)\nend\nfunction R.close(c)\n    c.closed=true\n    while c.recv.first do wake(c.recv.first) end\n    while c.send.first do wake(c.send.first,nil,'closed channel') end\nend\n\nlocal ffi\nlocal function native()\n    if not ffi then\n        local ok,mod=pcall(require,'ffi')\n        assert(ok,'C interop requires LuaJIT ffi')\n        ffi=mod\n    end\n    return ffi\nend\nfunction R.cdef(decl) return native().cdef(decl) end\nfunction R.loadlib(name) return native().load(name) end\nfunction R.cstr(ptr) return native().string(ptr) end\n-- FFI returns 64-bit integers as cdata. Convert them to Simp numbers.\nfunction R.cvalue(v)\n    if type(v)~='cdata' then return v end\n    local s=tostring(v)\n    local digits=s:match('^(-?%d+)LL$') or s:match('^(-?%d+)ULL$')\n    if digits then return R.num(digits) end\n    return v\nend\n-- C takes machine numbers: convert arbitrary-precision values at the boundary.\nlocal function cplain(v)\n    if type(v)=='table' and R.numeric(v) then return tonumber(R.numberKey(v)) end\n    return v\nend\nfunction R.cargs(...)\n    local n=select('#',...)\n    local a={}\n    for i=1,n do a[i]=cplain((select(i,...))) end\n    return unpack(a,1,n)\nend\nR.C=setmetatable({}, {\n    __index=function(_,name) return function(...) return R.cvalue(native().C[name](R.cargs(...))) end end,\n    __call=function(_,name,...) return R.cvalue(native().C[name](R.cargs(...))) end\n})\nend\n\n-- Embedded after local R = {}. Magnitudes are unsigned decimal strings;\n-- scale counts fractional places. Keep native results short enough that\n-- LuaJIT's default tostring never rounds them or switches to exponent form.\ndo\n    local mt = {}\n    local function trim(s)\n        local i = s:find('[^0]')\n        return i and s:sub(i) or '0'\n    end\n\n    local function pad(s, n)\n        if s == '0' or n == 0 then return s end\n        return s .. string.rep('0', n)\n    end\n\n    local function make(sign, digits, scale)\n        digits = trim(digits)\n        if digits == '0' then return 0 end\n        if scale < 0 then\n            digits, scale = pad(digits, -scale), 0\n        elseif scale > 0 then\n            local last = #digits\n            while scale > 0 and digits:byte(last) == 48 do\n                last, scale = last - 1, scale - 1\n            end\n            digits = digits:sub(1, last)\n        end\n        if scale == 0 and #digits <= 14 then return sign * tonumber(digits) end\n        return setmetatable({sign = sign, digits = digits, scale = scale}, mt)\n    end\n\n    function R.num(s)\n        if type(s) ~= 'string' then error('expected numeric string') end\n        local body, exp = s:match('^([+-]?[%d.]+)[eE]([+-]?%d+)$')\n        local prefix, whole, frac = (body or s):match('^([+-]?)(%d*)%.?(%d*)$')\n        if not prefix or whole .. frac == '' then error('invalid number: ' .. s) end\n        exp = tonumber(exp or '0')\n        if exp < -1000000 or exp > 1000000 then error('decimal exponent out of range') end\n        return make(prefix == '-' and -1 or 1, whole .. frac, #frac - exp)\n    end\n\n    function R.numeric(v)\n        if type(v) == 'number' then return v > -math.huge and v < math.huge end\n        return type(v) == 'table' and getmetatable(v) == mt\n    end\n\n    local function parts(v)\n        if not R.numeric(v) then error('expected finite number') end\n        if type(v) == 'table' then return v.sign, v.digits, v.scale end\n        if v == 0 then return 1, '0', 0 end\n        if v % 1 ~= 0 then return parts(R.num(tostring(v))) end\n        local s = math.type and math.type(v) == 'integer' and tostring(v) or string.format('%.0f', v)\n        if v < 0 then return -1, s:sub(2), 0 end\n        return 1, s, 0\n    end\n\n    function R.numberKey(v)\n        local sign, d, k = parts(v)\n        if k >= #d then\n            d = '0.' .. string.rep('0', k - #d) .. d\n        elseif k > 0 then\n            d = d:sub(1, #d-k) .. '.' .. d:sub(#d-k+1)\n        end\n        return (sign < 0 and '-' or '') .. d\n    end\n\n    local function cmp(a, b)\n        if #a ~= #b then return #a < #b and -1 or 1 end\n        if a == b then return 0 end\n        return a < b and -1 or 1\n    end\n\n    local function align(a, i, b, j)\n        local k = math.max(i, j)\n        return pad(a, k-i), pad(b, k-j), k\n    end\n\n    function R.compare(x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if s ~= t then return s end\n        return s * cmp(align(a, i, b, j))\n    end\n\n    function R.neg(x)\n        local s, a, i = parts(x)\n        return make(-s, a, i)\n    end\n\n    -- Compute a + direction*b, with a >= b for subtraction.\n    local function combine(a, b, direction)\n        local out, carry = {}, 0\n        local n = math.max(#a, #b)\n        for p = 0, n-1 do\n            local x = p < #a and a:byte(#a-p)-48 or 0\n            local y = p < #b and b:byte(#b-p)-48 or 0\n            local z = x + direction*y + carry\n            out[n-p+1] = string.char(48 + z%10)\n            carry = math.floor(z/10)\n        end\n        out[1] = carry == 1 and '1' or ''\n        return trim(table.concat(out))\n    end\n\n    -- Base 10^6 keeps each multiply-accumulate below 2^53 on LuaJIT.\n    local function chunks(d)\n        local v = {}\n        for i = #d, 1, -6 do v[#v+1] = tonumber(d:sub(math.max(1, i-5), i)) end\n        return v\n    end\n\n    local function mul(a, b)\n        if a == '0' or b == '0' then return '0' end\n        local x, y, out = chunks(a), chunks(b), {}\n        for i = 1, #x do\n            local carry = 0\n            for j = 1, #y do\n                local p = i+j-1\n                local z = x[i]*y[j] + (out[p] or 0) + carry\n                out[p], carry = z%1000000, math.floor(z/1000000)\n            end\n            out[i+#y] = carry\n        end\n        local text = {}\n        for i = #out, 1, -1 do text[#text+1] = string.format('%06d', out[i]) end\n        return trim(table.concat(text))\n    end\n\n    local function divide(a, b, fractional)\n        if b == '0' then error('division by zero') end\n        local multiples = {[0] = '0', b}\n        for n = 2, 9 do multiples[n] = combine(multiples[n-1], b, 1) end\n        local rem, out = '0', {}\n        local function step(d)\n            rem = trim(rem .. d)\n            local n = 9\n            while cmp(rem, multiples[n]) < 0 do n = n-1 end\n            if n > 0 then rem = combine(rem, multiples[n], -1) end\n            out[#out+1] = string.char(48+n)\n        end\n        for p = 1, #a do step(a:sub(p,p)) end\n        local q = trim(table.concat(out))\n        if not fractional or rem == '0' then return q, rem, 0 end\n\n        -- A terminating reduced denominator divides 10^k for k <= log2(b).\n        -- Continue far enough to distinguish it from a repeating quotient.\n        local limit = math.max(4*#b, #b+34)\n        out = {}\n        while rem ~= '0' and #out < limit do step('0') end\n        local frac = table.concat(out)\n        if rem ~= '0' then\n            if #q > 34 then return pad(q:sub(1,34), #q-34), rem, 0 end\n            local places = q == '0' and frac:find('[^0]')+33 or 34-#q\n            frac = frac:sub(1, places)\n        end\n        return q .. frac, rem, #frac\n    end\n\n    local function power(x, sign, exponent, scale)\n        if scale ~= 0 then error('expected integer exponent') end\n        if exponent == '0' then return 1 end\n        if R.compare(x, 0) == 0 then\n            if sign < 0 then error('division by zero') end\n            return 0\n        end\n        if R.compare(x, 1) == 0 then return 1 end\n        if R.compare(x, -1) == 0 then return exponent:byte(-1)%2 == 0 and 1 or -1 end\n        local n = tonumber(exponent)\n        if n > 9007199254740991 then error('power exponent out of range') end\n        local result = 1\n        while n > 0 do\n            if n%2 == 1 then result = R.arith('*', result, x) end\n            n = math.floor(n/2)\n            if n > 0 then x = R.arith('*', x, x) end\n        end\n        if sign < 0 then return R.arith('/', 1, result) end\n        return result\n    end\n\n    function R.arith(op, x, y)\n        local s, a, i = parts(x)\n        local t, b, j = parts(y)\n        if op == '*' then return make(s*t, mul(a,b), i+j) end\n        if op == '^' or op == '**' then return power(x, t, b, j) end\n        local k\n        a, b, k = align(a, i, b, j)\n        if op == '+' or op == '-' then\n            if op == '-' then t = -t end\n            if s == t then return make(s, combine(a,b,1), k) end\n            if cmp(a,b) < 0 then return make(t, combine(b,a,-1), k) end\n            return make(s, combine(a,b,-1), k)\n        end\n        if op == '/' or op == '//' or op == '%' then\n            local q, r, places = divide(a, b, op == '/')\n            if op == '/' then return make(s*t, q, places) end\n            if s ~= t and r ~= '0' then\n                q, r = combine(q,'1',1), combine(b,r,-1)\n            end\n            if op == '%' then return make(t, r, k) end\n            return make(s*t, q, 0)\n        end\n        error('unknown arithmetic operator: ' .. tostring(op))\n    end\n\n    function R.abs(x)\n        if R.compare(x,0) < 0 then return R.neg(x) end\n        return x\n    end\n    function R.min(x,y)\n        if R.compare(x,y) <= 0 then return x end\n        return y\n    end\n    function R.max(x,y)\n        if R.compare(x,y) >= 0 then return x end\n        return y\n    end\n    function R.clamp(x,lo,hi)\n        assert(R.compare(lo,hi) <= 0,'clamp bounds reversed')\n        if R.compare(x,lo) < 0 then return lo end\n        if R.compare(x,hi) > 0 then return hi end\n        return x\n    end\n    function R.floor(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s < 0 and -1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s < 0 and frac:find('[^0]') then return R.arith('-',v,1) end\n        return v\n    end\n    function R.ceil(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        if #a <= k then return s > 0 and 1 or 0 end\n        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)\n        local v = make(s,whole,0)\n        if s > 0 and frac:find('[^0]') then return R.arith('+',v,1) end\n        return v\n    end\n    function R.round(x)\n        local s,a,k = parts(x)\n        if k == 0 then return make(s,a,0) end\n        local whole = #a > k and a:sub(1,#a-k) or '0'\n        local frac = #a > k and a:sub(#a-k+1) or string.rep('0',k-#a)..a\n        local v = make(1,whole,0)\n        if frac:byte(1) >= 53 then v = R.arith('+',v,1) end\n        if s < 0 then return R.neg(v) end\n        return v\n    end\n    function R.gcd(a,b)\n        local _,_,ka = parts(a); local _,_,kb = parts(b)\n        assert(ka == 0 and kb == 0,'gcd expects integers')\n        local x,y = R.abs(a),R.abs(b)\n        while R.compare(y,0) ~= 0 do\n            local r = R.arith('%',x,y)\n            x,y = y,R.abs(r)\n        end\n        return x\n    end\n    function R.divmod(a,b)\n        return R.tuple(R.arith('//',a,b), R.arith('%',a,b))\n    end\n    function R.sqrt(x)\n        if R.compare(x,0) < 0 then error('sqrt of negative number') end\n        if R.compare(x,0) == 0 then return 0 end\n        local approx = tonumber(R.numberKey(x))\n        if not approx or approx == math.huge then error('number out of range for sqrt') end\n        local y = R.num(string.format('%.17g',math.sqrt(approx)))\n        for _=1,8 do y = R.arith('/',R.arith('+',y,R.arith('/',x,y)),2) end\n        return y\n    end\n    function R.pow(x,y) return R.arith('^',x,y) end\n    function R.parse_int(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?%d+$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.parse_decimal(text)\n        if type(text) ~= 'string' or not text:match('^[+-]?[%d%.]+[eE]?[+-]?%d*$') then return R.None end\n        local ok,v = pcall(R.num,text)\n        if not ok then return R.None end\n        return R.Some(v)\n    end\n    function R.random() return math.random() end\n    function R.random_int(lo,hi)\n        local a,b = tonumber(R.numberKey(lo)),tonumber(R.numberKey(hi))\n        assert(a and b and a <= b,'invalid random range')\n        return math.random(a,b)\n    end\n    function R.random_seed(seed)\n        math.randomseed(tonumber(R.numberKey(seed)))\n        return R.None\n    end\n\n    mt.__tostring, mt.__unm = R.numberKey, R.neg\n    mt.__eq = function(a,b) return R.compare(a,b) == 0 end\n    mt.__lt = function(a,b) return R.compare(a,b) < 0 end\n    mt.__le = function(a,b) return R.compare(a,b) <= 0 end\n    for name, op in pairs({__add='+', __sub='-', __mul='*', __div='/', __idiv='//', __mod='%', __pow='^'}) do\n        mt[name] = function(a,b) return R.arith(op,a,b) end\n    end\nend\n\ndo\nlocal unpack = table.unpack or unpack\nlocal spread, kw, named = {}, {}, {}\nfunction R.spread(list) return setmetatable({list}, spread) end\nfunction R.kw(map) return setmetatable({map}, kw) end\nfunction R.named(name,value) return setmetatable({name,value}, named) end\n\nfunction R.args(...)\n    local a,k = R.list(), R.map('',{})\n    local function keyword(name,value)\n        assert(type(name)=='string', 'expected string keyword')\n        assert(R.get(k,name)==nil, 'duplicate keyword: '..name)\n        R.set(k,name,value)\n    end\n    for i=1,select('#',...) do\n        local v = select(i,...)\n        local marker = getmetatable(v)\n        if marker==spread then\n            assert(R.is(v[1],'List') or R.is(v[1],'Tuple'), 'expected list to spread')\n            for _,x in ipairs(v[1]) do a[#a+1]=x end\n        elseif marker==kw then\n            assert(type(v[1])=='table' and v[1].entries, 'expected keyword map')\n            for _,e in ipairs(v[1].order) do keyword(e.key,e.value) end\n        elseif marker==named then\n            keyword(v[1],v[2])\n        else\n            assert(v~=nil, 'use None instead of nil')\n            a[#a+1]=v\n        end\n    end\n    return a,k\nend\n\n-- Keep keywords marked so forwarding through a vararg wrapper is lossless.\nfunction R.call(fn,...)\n    for i=1,select('#',...) do\n        local marker = getmetatable((select(i,...)))\n        if marker==spread or marker==kw or marker==named then\n            local a,k = R.args(...)\n            if #k.order>0 then a[#a+1]=R.kw(k) end\n            return fn(unpack(a))\n        end\n    end\n    return fn(...)\nend\n\nlocal callable = {__call=function(self,...) return R.call(self.fn,...) end}\nlocal nameKey,docKey,wrappedKey = R.atom('name'),R.atom('doc'),R.atom('wrapped')\nfunction R.fn(name,fn,doc)\n    return setmetatable({kind='Fn',fn=R.catch(fn),[nameKey]=name,[docKey]=doc or R.None,[wrappedKey]=R.None}, callable)\nend\nR.FunTools = {__module=true}\nfunction R.FunTools.wraps(original)\n    return function(wrapper)\n        if type(wrapper)=='function' then wrapper=R.fn(original[nameKey],wrapper) end\n        wrapper[nameKey],wrapper[docKey],wrapper[wrappedKey] = original[nameKey],original[docKey],original\n        return wrapper\n    end\nend\nfunction R.field(v,name)\n    if v.__module then\n        assert(v[name]~=nil,'unknown field: '..name)\n        return v[name]\n    end\n    return R.get(v,R.atom(name))\nend\nfunction R.dot(receiver,name,fallback,...)\n    if receiver==R.C then return R.call(R.C[name],...) end\n    if type(receiver)=='table' and receiver.__module then\n        assert(name:sub(1,1)~='_', 'private module field: '..name)\n        local field = R.get(receiver,name)\n        assert(field~=nil, 'unknown module field: '..name)\n        return R.call(field,...)\n    end\n    if type(receiver)=='table' and (receiver.entries or receiver.kind=='Fn') then\n        local field=R.get(receiver,R.atom(name))\n        if field~=nil then return R.call(field,...) end\n    end\n    return R.call(fallback,receiver,...)\nend\n\nlocal function kind(v)\n    if R.numeric(v) then return 'Num' end\n    local t = type(v)\n    if t=='table' then return rawget(v,'kind') or t end\n    if t=='string' then return 'Str' end\n    if t=='boolean' then return 'Bool' end\n    if t=='function' then return 'Fn' end\n    return t\nend\n\n-- Split only outside nested generic arguments.\nlocal function split(s,sep)\n    local parts,start,depth = {},1,0\n    for i=1,#s do\n        local c=s:sub(i,i)\n        if c=='[' or c=='<' or c=='{' then depth=depth+1\n        elseif c==']' or c=='>' or c=='}' then depth=depth-1\n        elseif depth==0 and c==sep then\n            parts[#parts+1]=s:sub(start,i-1)\n            start=i+1\n        end\n    end\n    parts[#parts+1]=s:sub(start)\n    return parts\nend\nlocal function isChar(v)\n    return type(v)=='string' and v:match('^[%z\\1-\\127\\194-\\244][\\128-\\191]*$')~=nil\nend\nlocal function dynamicType(v)\n    local t=kind(v)\n    if t=='Num' then return R.numberKey(v):find('%.') and 'Decimal' or 'Int' end\n    if t=='Str' and isChar(v) then return 'Char' end\n    return t\nend\nlocal function matches(v,s,G)\n    local union=split(s,'|')\n    if #union>1 then\n        -- Only commit bindings from a successful alternative.\n        for _,alt in ipairs(union) do\n            local trial=setmetatable({}, {__index=G})\n            if matches(v,alt,trial) then\n                for name,t in pairs(trial) do G[name]=t end\n                return true\n            end\n        end\n        return false\n    end\n    local record,keys=s:match('^([%w_]+)%%{(.*)}$')\n    if record then\n        if kind(v)~=record or type(v)~='table' or not v.entries then return false end\n        local required,extras={},{}\n        for k in keys:gmatch('[^,]+') do\n            local prefix=k:sub(1,1)\n            if prefix==\"'\" then extras[#extras+1]=k\n            else\n                local key\n                if prefix=='@' then key=R.atom(k:sub(2))\n                else key=k:sub(2):gsub('..',function(pair) return string.char(tonumber(pair,16)) end) end\n                if R.get(v,key)==nil then return false end\n                required[key]=true\n            end\n        end\n        if #extras==0 then return true end\n        local function accepts(extra,t)\n            local g=G[extra]\n            if g==nil then return true end\n            if type(g)=='string' then return g==t end\n            if type(g)=='table' then return g[t]==true end\n            return false\n        end\n        local function repr(key)\n            if type(key)=='string' then return 's'..key end\n            if R.numeric(key) then return 'n'..R.numberKey(key) end\n            if type(key)=='table' and key.kind=='Atom' then return 'a'..key.name end\n            return type(key)..R.str(key)\n        end\n        local available={}\n        for _,e in ipairs(v.order) do\n            if not required[e.key] then\n                available[#available+1]={key=e.key,type=dynamicType(e.key)}\n            end\n        end\n        table.sort(available,function(a,b)\n            if a.type~=b.type then return a.type<b.type end\n            return repr(a.key)<repr(b.key)\n        end)\n        local assignment,used,results={},{},{}\n        local found=false\n        local function search(pos)\n            if pos>#extras then\n                found=true\n                for i,extra in ipairs(extras) do\n                    local set=results[extra]\n                    if not set then set={}; results[extra]=set end\n                    set[assignment[i]]=true\n                end\n                return\n            end\n            local extra=extras[pos]\n            for idx,cand in ipairs(available) do\n                if not used[idx] and accepts(extra,cand.type) then\n                    used[idx]=true\n                    assignment[pos]=cand.type\n                    search(pos+1)\n                    used[idx]=false\n                    assignment[pos]=nil\n                end\n            end\n        end\n        search(1)\n        if not found then return false end\n        for extra,set in pairs(results) do G[extra]=set end\n        return true\n    end\n    local base,args=s:match('^([%w_]+)%[(.*)%]$')\n    if not base then base,args=s:match('^([%w_]+)<(.*)>$') end\n    if not base then base,args=s:match(\"^([%w_]+)('[%w_]+)$\") end\n    base=base or s\n    if base=='Any' then return true end\n    if base:sub(1,1)==\"'\" then\n        local t=dynamicType(v)\n        if type(G[base])=='table' then\n            if not G[base][t] then return false end\n            G[base]=t\n            return true\n        end\n        if G[base] then return G[base]==t end\n        G[base]=t\n        return true\n    end\n    if base=='Option' then return v==R.None or (R.is(v,'Some',1) and (not args or matches(v[1],args,G))) end\n    if base=='Result' then return R.is(v,'Ok',1) or R.is(v,'Err',1) end\n    if base=='Decimal' then return R.numeric(v) end\n    if base=='Char' then return isChar(v) end\n    if base=='Number' then return R.numeric(v) end\n    if base=='Int' then return R.numeric(v) and not R.numberKey(v):find('%.') end\n    if kind(v)~=base then return false end\n    if not args then return true end\n    local types=split(args,',')\n    if base=='List' then\n        if #types~=1 then return false end\n        for _,x in ipairs(v) do if not matches(x,types[1],G) then return false end end\n    elseif base=='Map' then\n        if #types~=2 then return false end\n        for _,e in ipairs(v.order) do\n            if not matches(e.key,types[1],G) or not matches(e.value,types[2],G) then return false end\n        end\n    elseif base=='Tuple' then\n        if #types~=#v then return false end\n        for i,t in ipairs(types) do if not matches(v[i],t,G) then return false end end\n    end\n    return true\nend\nfunction R.typed(value,s,G,label)\n    assert(matches(value,(s:gsub('%s+','')),G or {}), 'expected '..(label or s)..', got '..kind(value))\n    return value\nend\nR.listAssign = R.assign\nfunction R.assign(old,new)\n    assert(kind(old)==kind(new), 'cannot assign '..kind(new)..' to '..kind(old))\n    return new\nend\n\nR.ops = {}\nlocal active = setmetatable({}, {__mode='k'})\nfunction R.bin(op,a,b)\n    local fn=R.ops[op]\n    if fn then\n        -- Re-entering the same operator from its overload uses the built-in.\n        local thread=coroutine.running() or R\n        local busy=active[thread] or {}\n        if not busy[op] then\n            active[thread],busy[op]=busy,true\n            local ok,result=pcall(R.call,fn,a,b)\n            busy[op]=nil\n            if not ok then error(result,0) end\n            return result\n        end\n    end\n    if op=='in' then return R.contains(b,a) end\n        if op=='is' then return rawequal(a,b) end\n        if op=='==' then return R.eq(a,b) end\n    if op=='!=' or op=='~=' then return not R.eq(a,b) end\n    local cmp\n    if R.numeric(a) and R.numeric(b) then\n        if op~='<' and op~='>' and op~='<=' and op~='>=' then return R.arith(op,a,b) end\n        cmp=R.compare(a,b)\n    elseif type(a)=='string' and type(b)=='string' then\n        if op=='+' or op=='..' then return a..b end\n        if op=='/' then\n            if a=='' then return b end\n            return (a:gsub('/+$',''))..'/'..(b:gsub('^/+',''))\n        end\n        cmp=a==b and 0 or (a<b and -1 or 1)\n    end\n    if cmp then\n        if op=='<' then return cmp<0 end\n        if op=='>' then return cmp>0 end\n        if op=='<=' then return cmp<=0 end\n        if op=='>=' then return cmp>=0 end\n    end\n    error('unsupported operator: '..kind(a)..' '..op..' '..kind(b))\nend\n\n-- ", R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("96"))), "?"), R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("96"))), " raises an unwind marker that R.catch turns into an early return from\n-- the innermost R.fn call. This keeps ? usable inside short-circuit\n-- expressions, arguments, closures and if-expressions.\nlocal unwind = {}\nfunction R.propagate(v)\n    if R.is(v,'Err') or v==R.None then\n        error({[unwind]=true,value=v},0)\n    end\n    assert(R.is(v,'Ok',1) or R.is(v,'Some',1),'expected Result or Option')\n    return v[1]\nend\nfunction R.catch(fn)\n    return function(...)\n        local ok,value=pcall(fn,...)\n        if ok then return value end\n        if type(value)=='table' and value[unwind] then return value.value end\n        error(value,0)\n    end\nend\nend\n\n-- Higher-level pure Lua standard library used by the implicit Prelude.\ndo\nlocal task_join = R.join\nlocal function kind(v) return type(v)=='table' and v.kind or nil end\nlocal function is_some(v) return R.is(v,'Some',1) end\nlocal function is_ok(v) return R.is(v,'Ok',1) end\nlocal function is_err(v) return R.is(v,'Err',1) end\nlocal function present(v) return is_some(v) or is_ok(v) end\nlocal function message(v)\n    if type(v)=='string' then return v end\n    return R.str(v)\nend\nlocal function order(a,b)\n    if R.numeric(a) and R.numeric(b) then return R.compare(a,b) end\n    if a < b then return -1 end\n    if a > b then return 1 end\n    return 0\nend\nlocal function utf8chars(s)\n    local out = {}\n    local i,n = 1,#s\n    while i <= n do\n        local b = s:byte(i)\n        local width = 1\n        if b >= 240 then width = 4 elseif b >= 224 then width = 3 elseif b >= 192 then width = 2 end\n        if i + width - 1 > n then width = 1 end\n        out[#out+1] = s:sub(i,i+width-1)\n        i = i + width\n    end\n    return out\nend\n\n-- ---- strings ----\nfunction R.split(text, separator)\n    assert(type(text)=='string' and type(separator)=='string','split expects strings')\n    local out = R.list()\n    if separator == '' then\n        out = utf8chars(text)\n        return out\n    end\n    local pos = 1\n    while true do\n        local first,last = text:find(separator,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        pos = last + 1\n    end\n    return out\nend\nfunction R.join(items, separator)\n    if separator == nil then return task_join(items) end\n    assert(type(separator)=='string','join separator must be a string')\n    local parts = {}\n    local i = 0\n    for value in R.iter(items) do\n        i = i + 1\n        parts[i] = type(value)=='string' and value or R.str(value)\n    end\n    return table.concat(parts,separator)\nend\nfunction R.lower(text)\n    assert(type(text)=='string','lower expects a string')\n    return string.lower(text)\nend\nfunction R.upper(text)\n    assert(type(text)=='string','upper expects a string')\n    return string.upper(text)\nend\nfunction R.trim(text)\n    assert(type(text)=='string','trim expects a string')\n    return (text:gsub('^%s+',''):gsub('%s+$',''))\nend\nfunction R.trim_start(text)\n    assert(type(text)=='string','trim_start expects a string')\n    return (text:gsub('^%s+',''))\nend\nfunction R.trim_end(text)\n    assert(type(text)=='string','trim_end expects a string')\n    return (text:gsub('%s+$',''))\nend\nfunction R.starts_with(text,prefix)\n    assert(type(text)=='string' and type(prefix)=='string','starts_with expects strings')\n    return text:sub(1,#prefix) == prefix\nend\nfunction R.ends_with(text,suffix)\n    assert(type(text)=='string' and type(suffix)=='string','ends_with expects strings')\n    return suffix == '' or text:sub(#text-#suffix+1) == suffix\nend\nfunction R.replace(text,old,new)\n    assert(type(text)=='string' and type(old)=='string' and type(new)=='string','replace expects strings')\n    if old == '' then return text end\n    local out,pos = {},1\n    while true do\n        local first,last = text:find(old,pos,true)\n        if not first then out[#out+1] = text:sub(pos); break end\n        out[#out+1] = text:sub(pos,first-1)\n        out[#out+1] = new\n        pos = last + 1\n    end\n    return table.concat(out)\nend\nfunction R.utf8_len(text)\n    assert(type(text)=='string','utf8_len expects a string')\n    return #utf8chars(text)\nend\nfunction R.utf8_chars(text)\n    assert(type(text)=='string','utf8_chars expects a string')\n    local out = R.list()\n    for _,ch in ipairs(utf8chars(text)) do out[#out+1] = ch end\n    return out\nend\nfunction R.utf8_slice(text,first,last)\n    assert(type(text)=='string','utf8_slice expects a string')\n    local chars = utf8chars(text)\n    local i = first and tonumber(R.numberKey(first)) or 0\n    local j = last and tonumber(R.numberKey(last)) or #chars\n    assert(i >= 0 and j >= i and j <= #chars,'utf8_slice out of bounds')\n    local out = {}\n    for p=i+1,j do out[#out+1] = chars[p] end\n    return table.concat(out)\nend\n\n-- ---- Option and Result ----\nfunction R.is_some(v) return is_some(v) end\nfunction R.is_none(v) return v == R.None end\nfunction R.is_ok(v) return is_ok(v) end\nfunction R.is_err(v) return is_err(v) end\nfunction R.ok(v)\n    if is_ok(v) then return R.Some(v[1]) end\n    if is_err(v) then return R.None end\n    if v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.err(v)\n    if is_err(v) then return R.Some(v[1]) end\n    if is_ok(v) then return R.None end\n    error('expected Result')\nend\nfunction R.unwrap(v)\n    if present(v) then return v[1] end\n    if v == R.None then error('called unwrap on None') end\n    if is_err(v) then error('called unwrap on Err: '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.unwrap_err(v)\n    if is_err(v) then return v[1] end\n    if is_ok(v) then error('called unwrap_err on Ok: '..R.str(v[1])) end\n    error('expected Result')\nend\nfunction R.expect(v,text)\n    if present(v) then return v[1] end\n    local msg = message(text)\n    if v == R.None then error(msg..': None') end\n    if is_err(v) then error(msg..': '..R.str(v[1])) end\n    error('expected Option or Result')\nend\nfunction R.expect_err(v,text)\n    if is_err(v) then return v[1] end\n    local msg = message(text)\n    if is_ok(v) then error(msg..': Ok('..R.str(v[1])..')') end\n    error('expected Result')\nend\nfunction R.unwrap_or(v,fallback)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.unwrap_or_else(v,fn)\n    if present(v) then return v[1] end\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.map_err(v,fn)\n    if is_err(v) then return R.Err(fn(v[1])) end\n    if is_ok(v) or v == R.None or is_some(v) then return v end\n    error('expected Result or Option')\nend\nfunction R.and_then(v,fn)\n    if v == R.None or is_err(v) then return v end\n    if present(v) then return fn(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.or_else(v,fn)\n    if v == R.None then return fn() end\n    if is_err(v) then return fn(v[1]) end\n    if present(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.option_or(v,fallback)\n    if present(v) then return v end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.ok_or(v,err)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(err) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.ok_or_else(v,fn)\n    if is_some(v) then return R.Ok(v[1]) end\n    if v == R.None then return R.Err(fn()) end\n    if is_ok(v) or is_err(v) then return v end\n    error('expected Option or Result')\nend\nfunction R.is_some_and(v,predicate)\n    if not is_some(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.is_ok_and(v,predicate)\n    if not is_ok(v) then return false end\n    return predicate(v[1]) == true\nend\nfunction R.inspect(v,fn)\n    if present(v) then fn(v[1]) end\n    return v\nend\nfunction R.map_or(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None or is_err(v) then return fallback end\n    error('expected Option or Result')\nend\nfunction R.map_or_else(v,fallback,fn)\n    if present(v) then return fn(v[1]) end\n    if v == R.None then return fallback() end\n    if is_err(v) then return fallback(v[1]) end\n    error('expected Option or Result')\nend\nfunction R.flatten(v)\n    if present(v) then return v[1] end\n    if v == R.None or is_err(v) then return v end\n    error('expected Option or Result')\nend\n\n-- ---- collections ----\nfunction R.flat_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        for nested in R.iter(fn(value)) do out[#out+1] = nested end\n    end\n    return out\nend\nfunction R.filter_map(items,fn)\n    local out = R.list()\n    for value in R.iter(items) do\n        local mapped = fn(value)\n        if is_some(mapped) then out[#out+1] = mapped[1] end\n    end\n    return out\nend\nfunction R.partition(items,predicate)\n    local yes,no = R.list(),R.list()\n    for value in R.iter(items) do\n        if predicate(value) then yes[#yes+1] = value else no[#no+1] = value end\n    end\n    return R.tuple(yes,no)\nend\nfunction R.group_by(items,keyfn)\n    local out = R.map('',{})\n    for value in R.iter(items) do\n        local key = keyfn(value)\n        local bucket = R.get(out,key)\n        if bucket == nil then bucket = R.list(); R.set(out,key,bucket) end\n        bucket[#bucket+1] = value\n    end\n    return out\nend\nfunction R.unique(items)\n    local out = R.list()\n    for value in R.iter(items) do\n        local exists = false\n        for _,seen in ipairs(out) do if R.eq(seen,value) then exists = true; break end end\n        if not exists then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.take(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'take count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then break end\n        out[#out+1] = value; i = i + 1\n    end\n    return out\nend\nfunction R.skip(items,count)\n    local n = tonumber(R.numberKey(count))\n    assert(n and n >= 0,'skip count must be nonnegative')\n    local out, i = R.list(),0\n    for value in R.iter(items) do\n        if i >= n then out[#out+1] = value end\n        i = i + 1\n    end\n    return out\nend\nfunction R.take_while(items,predicate)\n    local out = R.list()\n    for value in R.iter(items) do\n        if not predicate(value) then break end\n        out[#out+1] = value\n    end\n    return out\nend\nfunction R.skip_while(items,predicate)\n    local out, keeping = R.list(),false\n    for value in R.iter(items) do\n        if not keeping and not predicate(value) then keeping = true end\n        if keeping then out[#out+1] = value end\n    end\n    return out\nend\nfunction R.min_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) < 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.max_by(items,keyfn)\n    local found,best,bestKey = false,nil,nil\n    for value in R.iter(items) do\n        if not found then\n            found,best,bestKey = true,value,keyfn(value)\n        else\n            local key = keyfn(value)\n            if order(key,bestKey) > 0 then best,bestKey = value,key end\n        end\n    end\n    if not found then return R.None end\n    return R.Some(best)\nend\nfunction R.sort_by(items,keyfn)\n    local out = R.collect(items)\n    local keyed = {}\n    for i,value in ipairs(out) do keyed[i] = {value=value, key=keyfn(value), index=i} end\n    table.sort(keyed,function(a,b)\n        local c = order(a.key,b.key)\n        if c ~= 0 then return c < 0 end\n        return a.index < b.index\n    end)\n    for i,item in ipairs(keyed) do out[i] = item.value end\n    return out\nend\nfunction R.index_of(items,value) return R.find(items,value) end\nfunction R.sum_by(items,fn)\n    local sum = 0\n    for value in R.iter(items) do sum = R.arith('+',sum,fn(value)) end\n    return sum\nend\n\n-- ---- maps ----\nfunction R.entries(m)\n    assert(type(m)=='table' and m.entries,'entries expects a Map')\n    local out = R.list()\n    for tuple in R.iter(m) do out[#out+1] = tuple end\n    return out\nend\nfunction R.has_key(m,key)\n    assert(type(m)=='table' and m.entries,'has_key expects a Map')\n    return R.get(m,key) ~= nil\nend\nfunction R.get_or(m,key,fallback)\n    local value = R.get(m,key)\n    if value == nil then return fallback end\n    return value\nend\nfunction R.merge(a,b)\n    assert(type(a)=='table' and a.entries and type(b)=='table' and b.entries,'merge expects Maps')\n    local name = a.kind == 'Map' and '' or a.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(a.order) do R.set(out,e.key,e.value) end\n    for _,e in ipairs(b.order) do R.set(out,e.key,e.value) end\n    return out\nend\nfunction R.map_values(m,fn)\n    assert(type(m)=='table' and m.entries,'map_values expects a Map')\n    local name = m.kind == 'Map' and '' or m.kind\n    local out = R.map(name,{})\n    for _,e in ipairs(m.order) do R.set(out,e.key,fn(e.value)) end\n    return out\nend\nfunction R.put(m,key,value)\n    assert(type(m)=='table' and m.entries,'put expects a Map')\n    R.set(m,key,value)\n    return m\nend\nfunction R.update(m,key,fn)\n    assert(type(m)=='table' and m.entries,'update expects a Map')\n    local current = R.get(m,key)\n    if current == nil then return m end\n    R.set(m,key,fn(current))\n    return m\nend\n\n-- ---- files, environment and paths ----\nlocal function io_available() return type(io)=='table' and io.open ~= nil end\nfunction R.cli_args()\n    local out = R.list()\n    if type(arg) ~= 'table' then return out end\n    local n = 0\n    for k in pairs(arg) do if type(k)=='number' and k > n then n = k end end\n    for i=1,n do out[#out+1] = tostring(arg[i]) end\n    return out\nend\nfunction R.env(name)\n    assert(type(name)=='string','env expects a variable name')\n    local ok,value = pcall(function() return os.getenv(name) end)\n    if not ok or value == nil then return R.None end\n    return R.Some(value)\nend\nfunction R.read_file(path)\n    assert(type(path)=='string','read_file expects a path')\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'rb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local data = f:read('*a')\n    f:close()\n    if data == nil then return R.Err('cannot read file') end\n    return R.Ok(data)\nend\nfunction R.write_file(path,data)\n    assert(type(path)=='string','write_file expects a path')\n    if type(data) ~= 'string' then data = R.str(data) end\n    if not io_available() then return R.Err('io library unavailable') end\n    local f,err = io.open(path,'wb')\n    if not f then return R.Err(err or 'cannot open file') end\n    local ok,writeErr = f:write(data)\n    f:close()\n    if not ok then return R.Err(writeErr or 'cannot write file') end\n    return R.Ok(true)\nend\nfunction R.read_stdin()\n    if type(io) ~= 'table' or io.read == nil then return R.Err('io library unavailable') end\n    local data = io.read('*a')\n    if data == nil then return R.Err('cannot read stdin') end\n    return R.Ok(data)\nend\nfunction R.exit(code)\n    local n = code and tonumber(R.numberKey(code)) or 0\n    if os and os.exit then os.exit(n) end\n    return R.None\nend\nfunction R.path_join(a,b)\n    assert(type(a)=='string' and type(b)=='string','path_join expects strings')\n    if b:sub(1,1) == '/' or a == '' then return b end\n    if b == '' then return a end\n    if a:sub(-1) == '/' then return a..b end\n    return a..'/'..b\nend\nfunction R.path_dirname(path)\n    assert(type(path)=='string','path_dirname expects a string')\n    local trimmed = path:gsub('/+$','')\n    local i = trimmed:match('^.*()/')\n    if not i then return '.' end\n    if i == 1 then return '/' end\n    return trimmed:sub(1,i-1)\nend\nfunction R.path_basename(path)\n    assert(type(path)=='string','path_basename expects a string')\n    local trimmed = path:gsub('/+$','')\n    return trimmed:match('([^/]*)$') or ''\nend\nfunction R.path_ext(path)\n    assert(type(path)=='string','path_ext expects a string')\n    local base = path:match('([^/]*)$') or ''\n    local dot = base:match('()%.')\n    while dot do\n        local nextDot = base:match('()%.',dot+1)\n        if not nextDot then break end\n        dot = nextDot\n    end\n    if not dot or dot == 1 then return '' end\n    return base:sub(dot)\nend\nend\n\n\ndo\nlocal unpack = table.unpack or unpack\nlocal function wrap(lib,name)\n    return function(...)\n        local fn=assert(lib and lib[name], 'Lua library function unavailable: '..name)\n        local args = {...}\n        for i=1,#args do\n            local v=args[i]\n            if type(v)=='table' and R.numeric(v) then\n                args[i]=tonumber(R.numberKey(v))\n            end\n        end\n        local result = fn(unpack(args))\n        if result == nil then return R.None end\n        return result\n    end\nend\nR.Lua = {__module=true}\nR.Lua.string={__module=true}\nR.Lua.string.len=wrap(string,\"len\")\nR.Lua.string.lower=wrap(string,\"lower\")\nR.Lua.string.upper=wrap(string,\"upper\")\nR.Lua.string.reverse=wrap(string,\"reverse\")\nR.Lua.string.sub=wrap(string,\"sub\")\nR.Lua.string.rep=wrap(string,\"rep\")\nR.Lua.string.char=wrap(string,\"char\")\nR.Lua.string.format=wrap(string,\"format\")\nR.Lua.string.find=wrap(string,\"find\")\nR.Lua.string.match=wrap(string,\"match\")\nR.Lua.string.gmatch=wrap(string,\"gmatch\")\nR.Lua.string.gsub=wrap(string,\"gsub\")\nR.Lua.string.byte=wrap(string,\"byte\")\nR.Lua.math={__module=true}\nR.Lua.math.abs=wrap(math,\"abs\")\nR.Lua.math.ceil=wrap(math,\"ceil\")\nR.Lua.math.floor=wrap(math,\"floor\")\nR.Lua.math.sqrt=wrap(math,\"sqrt\")\nR.Lua.math.exp=wrap(math,\"exp\")\nR.Lua.math.log=wrap(math,\"log\")\nR.Lua.math.sin=wrap(math,\"sin\")\nR.Lua.math.cos=wrap(math,\"cos\")\nR.Lua.math.tan=wrap(math,\"tan\")\nR.Lua.math.rad=wrap(math,\"rad\")\nR.Lua.math.deg=wrap(math,\"deg\")\nR.Lua.math.min=wrap(math,\"min\")\nR.Lua.math.max=wrap(math,\"max\")\nR.Lua.math.fmod=wrap(math,\"fmod\")\nR.Lua.math.modf=function(x) local a,c=math.modf(tonumber(R.numberKey(x)) or x); return R.tuple(a,c) end\nR.Lua.math.random=wrap(math,\"random\")\nR.Lua.math.randomseed=wrap(math,\"randomseed\")\nR.Lua.table={__module=true}\nR.Lua.table.concat=wrap(table,\"concat\")\nR.Lua.table.insert=wrap(table,\"insert\")\nR.Lua.table.remove=wrap(table,\"remove\")\nR.Lua.table.sort=wrap(table,\"sort\")\nR.Lua.table.pack=wrap(table,\"pack\")\nR.Lua.os={__module=true}\nR.Lua.os.clock=wrap(os,\"clock\")\nR.Lua.os.time=wrap(os,\"time\")\nR.Lua.os.date=wrap(os,\"date\")\nend\n\n\ndo\n-- R.typed asserts on mismatch and can return false on success.\nfunction R.patternTyped(v,t,G)\n    local ok = pcall(R.typed,v,t,G)\n    return ok\nend\nfunction R.patternShape(v,tag)\n    return not v.entries and (v.tag==true)==tag\nend\nfunction R.patternMap(v,name)\n    return type(v)=='table' and v.entries~=nil and (name=='' or R.is(v,name))\nend\nfunction R.patternList(v,n)\n    return R.is(v,'List') and R.len(v)>=n\nend\nfunction R.patternPrefix(v,p)\n    return type(v)=='string' and v:sub(1,#p)==p\nend\nfunction R.patternAfter(v,p)\n    return v:sub(#p+1)\nend\nfunction R.patternArgs(a,k,names,rest,kw)\n    if not rest and #a>#names then return false end\n    local used={}\n    local count=0\n    for i,name in ipairs(names) do\n        if i<=#a then\n            if name and R.get(k,name)~=nil then return false end\n        else\n            if not name or used[name] or R.get(k,name)==nil then return false end\n            used[name]=true\n            count=count+1\n        end\n    end\n    return kw or count==R.len(k)\nend\nfunction R.patternArg(a,k,i,name)\n    if i<#a then return R.get(a,i) end\n    return R.get(k,name)\nend\nfunction R.patternRest(a,n)\n    local t=R.list()\n    for i=n+1,#a do t[#t+1]=a[i] end\n    return t\nend\nfunction R.patternKeys(k,names)\n    local used,t={},R.map('',{})\n    for _,name in ipairs(names) do if name then used[name]=true end end\n    for _,e in ipairs(k.order) do\n        if not used[e.key] then R.set(t,e.key,e.value) end\n    end\n    return t\nend\nend\n\nlocal P = {}\nP[\"filter\"] = R.fn(\"filter\",assert(R[\"filter\"]),\"Keep the elements for which predicate returns true. Returns a new list in encounter order and leaves the input unchanged.\\n\\nExample: "), R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("96"))), "[1, 2, 3].filter(|n|{n > 1})"), R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("96"))), " returns "), R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("96"))), "[2, 3]"), R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("96"))), ".\")\nP[\"map\"] = R.fn(\"map\",assert(R[\"transform\"]),\"Apply transform to each element and return the results in a new list.\\n\\nExample: "), R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("96"))), "[1, 2].map(|n|{n * 2})"), R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("96"))), " returns "), R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("96"))), "[2, 4]"), R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("96"))), ".\")\nP[\"transform\"] = R.fn(\"transform\",assert(R[\"transform\"]),\"Apply a function to each element and collect the results in order.\")\nP[\"size\"] = R.fn(\"size\",assert(R[\"size\"]),\"Count the elements in a collection, entries in a map, or bytes in a string.\")\nP[\"len\"] = R.fn(\"len\",assert(R[\"len\"]),\"Return the number of elements, map entries, or string bytes.\")\nP[\"empty\"] = R.fn(\"empty\",assert(R[\"empty\"]),\"Return true if the collection has no elements.\")\nP[\"all\"] = R.fn(\"all\",assert(R[\"all\"]),\"Return true if every element satisfies predicate. An empty input returns true.\")\nP[\"any\"] = R.fn(\"any\",assert(R[\"any\"]),\"Return true as soon as an element satisfies predicate. An empty input returns false.\")\nP[\"for_each\"] = R.fn(\"for_each\",assert(R[\"for_each\"]),\"Call action once for each element in iteration order.\")\nP[\"sum\"] = R.fn(\"sum\",assert(R[\"sum\"]),\"Add all elements, starting from zero.\")\nP[\"reduce\"] = R.fn(\"reduce\",assert(R[\"reduce\"]),\"Combine elements from left to right. Without an initial value the first element becomes the accumulator.\")\nP[\"fold\"] = R.fn(\"fold\",assert(R[\"fold\"]),\"Start with initial and call combine(accumulator, element) for each element.\")\nP[\"collect\"] = R.fn(\"collect\",assert(R[\"collect\"]),\"Copy an iterable into a new list, consuming an iterator if supplied.\")\nP[\"enumerate\"] = R.fn(\"enumerate\",assert(R[\"enumerate\"]),\"Yield (index, element) pairs. The first index defaults to zero.\")\nP[\"range\"] = R.fn(\"range\",assert(R[\"range\"]),\"Yield numbers up to but excluding stop. Start defaults to zero and step to one. The step must be nonzero.\")\nP[\"zip\"] = R.fn(\"zip\",assert(R[\"zip\"]),\"Pair corresponding elements in order, stopping at the shorter input.\")\nP[\"keys\"] = R.fn(\"keys\",assert(R[\"keys\"]),\"Return the keys in insertion order.\")\nP[\"values\"] = R.fn(\"values\",assert(R[\"values\"]),\"Return the values in key insertion order.\")\nP[\"at\"] = R.fn(\"at\",assert(R[\"at\"]),\"Return the element at a zero-based index. An invalid index raises an error.\")\nP[\"front\"] = R.fn(\"front\",assert(R[\"front\"]),\"Return the first element. An empty list raises an error.\")\nP[\"back\"] = R.fn(\"back\",assert(R[\"back\"]),\"Return the last element. An empty list raises an error.\")\nP[\"capacity\"] = R.fn(\"capacity\",assert(R[\"capacity\"]),\"Return the logical capacity, which is at least the current size.\")\nP[\"reserve\"] = R.fn(\"reserve\",assert(R[\"reserve\"]),\"Raise the logical capacity to at least count without changing the size.\")\nP[\"shrink_to_fit\"] = R.fn(\"shrink_to_fit\",assert(R[\"shrink_to_fit\"]),\"Set the logical capacity to the current size and return the same list.\")\nP[\"insert\"] = R.fn(\"insert\",assert(R[\"insert\"]),\"Insert value before the zero-based index and return the modified list.\")\nP[\"push_back\"] = R.fn(\"push_back\",assert(R[\"push_back\"]),\"Append value in place and return the same list.\")\nP[\"push_front\"] = R.fn(\"push_front\",assert(R[\"push_front\"]),\"Insert value at the beginning and return the modified list.\")\nP[\"push\"] = R.fn(\"push\",assert(R[\"push_back\"]),\"Append value in place. Alias for push_back.\")\nP[\"append\"] = R.fn(\"append\",assert(R[\"push_back\"]),\"Append one value and return the modified list.\")\nP[\"emplace_back\"] = R.fn(\"emplace_back\",assert(R[\"push_back\"]),\"Append one value in place. Alias for push_back.\")\nP[\"remove\"] = R.fn(\"remove\",assert(R[\"remove\"]),\"Remove and return the element at a zero-based index.\")\nP[\"pop_back\"] = R.fn(\"pop_back\",assert(R[\"pop_back\"]),\"Remove and return the last element. An empty list raises an error.\")\nP[\"pop_front\"] = R.fn(\"pop_front\",assert(R[\"pop_front\"]),\"Remove and return the first element. An empty list raises an error.\")\nP[\"pop\"] = R.fn(\"pop\",assert(R[\"pop_back\"]),\"Remove and return the last element. Alias for pop_back.\")\nP[\"erase\"] = R.fn(\"erase\",assert(R[\"erase\"]),\"Remove a key or index, or erase the half-open interval [start, stop) in place.\")\nP[\"clear\"] = R.fn(\"clear\",assert(R[\"clear\"]),\"Remove all elements or entries and return the same collection.\")\nP[\"resize\"] = R.fn(\"resize\",assert(R[\"resize\"]),\"Change the list size in place. New positions hold fill, defaulting to None.\")\nP[\"extend\"] = R.fn(\"extend\",assert(R[\"extend\"]),\"Append every element of other and return the modified list.\")\nP[\"assign\"] = R.fn(\"assign\",assert(R[\"listAssign\"]),\"Replace the contents with elements from another iterable or count copies of value.\")\nP[\"slice\"] = R.fn(\"slice\",assert(R[\"slice\"]),\"Copy elements from start inclusive to stop exclusive. Omitted bounds default to zero and the list size.\")\nP[\"swap\"] = R.fn(\"swap\",assert(R[\"swap\"]),\"Exchange the contents of two lists or swap two indexed elements in place.\")\nP[\"reverse\"] = R.fn(\"reverse\",assert(R[\"reverse\"]),\"Reverse the list in place and return it.\")\nP[\"sort\"] = R.fn(\"sort\",assert(R[\"sort\"]),\"Sort the list in place. An optional comparator returns true when its first argument belongs before its second.\")\nP[\"sorted\"] = R.fn(\"sorted\",assert(R[\"sorted\"]),\"Return a sorted copy without changing the input. The optional comparator must not block.\")\nP[\"find_if\"] = R.fn(\"find_if\",assert(R[\"find_if\"]),\"Return the zero-based index of the first matching element, or -1 if none matches.\")\nP[\"find\"] = R.fn(\"find\",assert(R[\"find\"]),\"Return the first zero-based index of value, or -1 if absent.\")\nP[\"contains\"] = R.fn(\"contains\",assert(R[\"contains\"]),\"Test whether the collection contains value. For maps this tests key membership.\")\nP[\"count\"] = R.fn(\"count\",assert(R[\"count\"]),\"Count the elements equal to value.\")\nP[\"split\"] = R.fn(\"split\",assert(R[\"split\"]),\"Split text by a literal separator. An empty separator splits into UTF-8 characters.\")\nP[\"join\"] = R.fn(\"join\",assert(R[\"join\"]),\"Join values with a separator. With one task argument, wait for the spawned task.\")\nP[\"lower\"] = R.fn(\"lower\",assert(R[\"lower\"]),\"Convert ASCII letters to lowercase.\")\nP[\"upper\"] = R.fn(\"upper\",assert(R[\"upper\"]),\"Convert ASCII letters to uppercase.\")\nP[\"trim\"] = R.fn(\"trim\",assert(R[\"trim\"]),\"Remove leading and trailing whitespace.\")\nP[\"trim_start\"] = R.fn(\"trim_start\",assert(R[\"trim_start\"]),\"Remove leading whitespace.\")\nP[\"trim_end\"] = R.fn(\"trim_end\",assert(R[\"trim_end\"]),\"Remove trailing whitespace.\")\nP[\"starts_with\"] = R.fn(\"starts_with\",assert(R[\"starts_with\"]),\"Return true when text starts with prefix.\")\nP[\"ends_with\"] = R.fn(\"ends_with\",assert(R[\"ends_with\"]),\"Return true when text ends with suffix.\")\nP[\"replace\"] = R.fn(\"replace\",assert(R[\"replace\"]),\"Replace every plain occurrence of old with new.\")\nP[\"utf8_len\"] = R.fn(\"utf8_len\",assert(R[\"utf8_len\"]),\"Count Unicode code points in text.\")\nP[\"utf8_chars\"] = R.fn(\"utf8_chars\",assert(R[\"utf8_chars\"]),\"Split text into single UTF-8 characters.\")\nP[\"utf8_slice\"] = R.fn(\"utf8_slice\",assert(R[\"utf8_slice\"]),\"Extract a zero-based half-open slice by Unicode code points.\")\nP[\"is_some\"] = R.fn(\"is_some\",assert(R[\"is_some\"]),\"Return true when value is Some.\")\nP[\"is_none\"] = R.fn(\"is_none\",assert(R[\"is_none\"]),\"Return true when value is None.\")\nP[\"is_ok\"] = R.fn(\"is_ok\",assert(R[\"is_ok\"]),\"Return true when value is Ok.\")\nP[\"is_err\"] = R.fn(\"is_err\",assert(R[\"is_err\"]),\"Return true when value is Err.\")\nP[\"ok\"] = R.fn(\"ok\",assert(R[\"ok\"]),\"Convert a Result to Option: Ok(x) becomes Some(x), Err becomes None.\")\nP[\"err\"] = R.fn(\"err\",assert(R[\"err\"]),\"Convert a Result to Option: Err(e) becomes Some(e), Ok becomes None.\")\nP[\"unwrap\"] = R.fn(\"unwrap\",assert(R[\"unwrap\"]),\"Unwrap Ok or Some, raising an error for Err or None.\")\nP[\"unwrap_err\"] = R.fn(\"unwrap_err\",assert(R[\"unwrap_err\"]),\"Unwrap the error of Err, raising an error for Ok.\")\nP[\"expect\"] = R.fn(\"expect\",assert(R[\"expect\"]),\"Unwrap Ok or Some, raising message with the failing value otherwise.\")\nP[\"expect_err\"] = R.fn(\"expect_err\",assert(R[\"expect_err\"]),\"Unwrap Err, raising message with Ok otherwise.\")\nP[\"unwrap_or\"] = R.fn(\"unwrap_or\",assert(R[\"unwrap_or\"]),\"Return the contained value, or fallback for Err and None.\")\nP[\"unwrap_or_else\"] = R.fn(\"unwrap_or_else\",assert(R[\"unwrap_or_else\"]),\"Return the contained value, or call fallback lazily for Err or None.\")\nP[\"map_err\"] = R.fn(\"map_err\",assert(R[\"map_err\"]),\"Transform an Err value, leaving Ok and Option values unchanged.\")\nP[\"and_then\"] = R.fn(\"and_then\",assert(R[\"and_then\"]),\"Chain Option or Result computations without nested matching.\")\nP[\"or_else\"] = R.fn(\"or_else\",assert(R[\"or_else\"]),\"Return the value when present, otherwise call a fallback producing a value.\")\nP[\"or\"] = R.fn(\"or\",assert(R[\"option_or\"]),\"Return the value when present, otherwise return the fallback value.\")\nP[\"ok_or\"] = R.fn(\"ok_or\",assert(R[\"ok_or\"]),\"Convert None to Err(err) and Some(x) to Ok(x).\")\nP[\"ok_or_else\"] = R.fn(\"ok_or_else\",assert(R[\"ok_or_else\"]),\"Convert None to Err(fallback()) and Some(x) to Ok(x).\")\nP[\"is_some_and\"] = R.fn(\"is_some_and\",assert(R[\"is_some_and\"]),\"Return true when Some exists and satisfies predicate.\")\nP[\"is_ok_and\"] = R.fn(\"is_ok_and\",assert(R[\"is_ok_and\"]),\"Return true when Ok exists and satisfies predicate.\")\nP[\"inspect\"] = R.fn(\"inspect\",assert(R[\"inspect\"]),\"Call action on the contained value when present and return the original value.\")\nP[\"map_or\"] = R.fn(\"map_or\",assert(R[\"map_or\"]),\"Map or return a default value when Err or None.\")\nP[\"map_or_else\"] = R.fn(\"map_or_else\",assert(R[\"map_or_else\"]),\"Map or call a lazy default function when Err or None.\")\nP[\"flatten\"] = R.fn(\"flatten\",assert(R[\"flatten\"]),\"Flatten a nested Option or Result by one level.\")\nP[\"flat_map\"] = R.fn(\"flat_map\",assert(R[\"flat_map\"]),\"Map each element to an iterable and concatenate the results.\")\nP[\"filter_map\"] = R.fn(\"filter_map\",assert(R[\"filter_map\"]),\"Map elements and keep only Some results.\")\nP[\"partition\"] = R.fn(\"partition\",assert(R[\"partition\"]),\"Split elements into a tuple of passing and failing lists.\")\nP[\"group_by\"] = R.fn(\"group_by\",assert(R[\"group_by\"]),\"Group elements into a Map keyed by the result of key.\")\nP[\"unique\"] = R.fn(\"unique\",assert(R[\"unique\"]),\"Remove duplicate elements while preserving first occurrence order.\")\nP[\"take\"] = R.fn(\"take\",assert(R[\"take\"]),\"Return at most count elements from the front.\")\nP[\"skip\"] = R.fn(\"skip\",assert(R[\"skip\"]),\"Return elements after skipping the first count.\")\nP[\"take_while\"] = R.fn(\"take_while\",assert(R[\"take_while\"]),\"Take elements while predicate is true.\")\nP[\"skip_while\"] = R.fn(\"skip_while\",assert(R[\"skip_while\"]),\"Skip elements while predicate is true, then keep the rest.\")\nP[\"min_by\"] = R.fn(\"min_by\",assert(R[\"min_by\"]),\"Return Some(element) with the smallest key, or None when empty.\")\nP[\"max_by\"] = R.fn(\"max_by\",assert(R[\"max_by\"]),\"Return Some(element) with the largest key, or None when empty.\")\nP[\"sort_by\"] = R.fn(\"sort_by\",assert(R[\"sort_by\"]),\"Return a copy sorted by the key returned from keyfn.\")\nP[\"index_of\"] = R.fn(\"index_of\",assert(R[\"index_of\"]),\"Return the zero-based index of value, or -1 when absent.\")\nP[\"sum_by\"] = R.fn(\"sum_by\",assert(R[\"sum_by\"]),\"Sum values produced by fn for every element.\")\nP[\"entries\"] = R.fn(\"entries\",assert(R[\"entries\"]),\"Return key-value pairs in insertion order.\")\nP[\"has_key\"] = R.fn(\"has_key\",assert(R[\"has_key\"]),\"Return true when key exists in the map.\")\nP[\"get_or\"] = R.fn(\"get_or\",assert(R[\"get_or\"]),\"Return the value for key, or fallback when the key is absent.\")\nP[\"merge\"] = R.fn(\"merge\",assert(R[\"merge\"]),\"Return a new map containing entries of left and right; right wins on duplicates.\")\nP[\"map_values\"] = R.fn(\"map_values\",assert(R[\"map_values\"]),\"Return a new map with transform applied to each entry value.\")\nP[\"put\"] = R.fn(\"put\",assert(R[\"put\"]),\"Set a key in place and return the map.\")\nP[\"update\"] = R.fn(\"update\",assert(R[\"update\"]),\"Replace an existing value with transform(value) and return the map.\")\nP[\"abs\"] = R.fn(\"abs\",assert(R[\"abs\"]),\"Return the absolute value.\")\nP[\"min\"] = R.fn(\"min\",assert(R[\"min\"]),\"Return the smaller of two numbers.\")\nP[\"max\"] = R.fn(\"max\",assert(R[\"max\"]),\"Return the larger of two numbers.\")\nP[\"clamp\"] = R.fn(\"clamp\",assert(R[\"clamp\"]),\"Clamp x into the inclusive range [low, high].\")\nP[\"floor\"] = R.fn(\"floor\",assert(R[\"floor\"]),\"Round down to an integer.\")\nP[\"ceil\"] = R.fn(\"ceil\",assert(R[\"ceil\"]),\"Round up to an integer.\")\nP[\"round\"] = R.fn(\"round\",assert(R[\"round\"]),\"Round to the nearest integer, halves away from zero.\")\nP[\"gcd\"] = R.fn(\"gcd\",assert(R[\"gcd\"]),\"Return the greatest common divisor of two integers.\")\nP[\"divmod\"] = R.fn(\"divmod\",assert(R[\"divmod\"]),\"Return the integer quotient and remainder as a tuple.\")\nP[\"parse_int\"] = R.fn(\"parse_int\",assert(R[\"parse_int\"]),\"Parse a decimal integer, returning None when invalid.\")\nP[\"parse_decimal\"] = R.fn(\"parse_decimal\",assert(R[\"parse_decimal\"]),\"Parse a decimal number, returning None when invalid.\")\nP[\"sqrt\"] = R.fn(\"sqrt\",assert(R[\"sqrt\"]),\"Return the square root with high-precision decimal iteration.\")\nP[\"pow\"] = R.fn(\"pow\",assert(R[\"pow\"]),\"Raise x to an integer power.\")\nP[\"random\"] = R.fn(\"random\",assert(R[\"random\"]),\"Return a random decimal in [0, 1).\")\nP[\"random_int\"] = R.fn(\"random_int\",assert(R[\"random_int\"]),\"Return a random integer in [low, high].\")\nP[\"random_seed\"] = R.fn(\"random_seed\",assert(R[\"random_seed\"]),\"Seed the pseudo-random generator.\")\nP[\"cli_args\"] = R.fn(\"cli_args\",assert(R[\"cli_args\"]),\"Return command line arguments as a list of strings.\")\nP[\"env\"] = R.fn(\"env\",assert(R[\"env\"]),\"Read an environment variable as Option'Str.\")\nP[\"read_file\"] = R.fn(\"read_file\",assert(R[\"read_file\"]),\"Read a whole file as Result'Str'Str.\")\nP[\"write_file\"] = R.fn(\"write_file\",assert(R[\"write_file\"]),\"Write text to a file, returning Ok(true) or Err(message).\")\nP[\"read_stdin\"] = R.fn(\"read_stdin\",assert(R[\"read_stdin\"]),\"Read all of standard input as Result'Str'Str.\")\nP[\"exit\"] = R.fn(\"exit\",assert(R[\"exit\"]),\"Exit the process with an integer status code.\")\nP[\"path_join\"] = R.fn(\"path_join\",assert(R[\"path_join\"]),\"Join two path segments.\")\nP[\"path_dirname\"] = R.fn(\"path_dirname\",assert(R[\"path_dirname\"]),\"Return the directory portion of a path.\")\nP[\"path_basename\"] = R.fn(\"path_basename\",assert(R[\"path_basename\"]),\"Return the final component of a path.\")\nP[\"path_ext\"] = R.fn(\"path_ext\",assert(R[\"path_ext\"]),\"Return the final extension including the dot, or an empty string.\")\n\n\n") end
            do return R.None end
        end
    end
    error("no matching clause for runtime_bundle")
end)
simp_main = R.fn("main", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            local v_args = R.call(P["cli_args"])
            if R.bin("<", R.call(P["len"], v_args), R.num("2")) then
                do local unused = R.call(R["print"], "usage: simpc INPUT.simp OUTPUT.lua") end
                do local unused = R.call(P["exit"], R.num("1")) end
                do return R.None end
            end
            local v_src = R.call(P["unwrap"], R.call(P["read_file"], R.get(v_args, R.num("0"))))
            local v_toks = R.call(simp_Lexer__lex, v_src)
            local v_ps = R.list(v_toks, R.num("0"), false, R.list())
            local v_stmts = R.call(simp_Parser__parse_program, v_ps)
            local v_ctx = R.list(R.list(), R.list(), R.list(), R.list(), R.list(), R.list(), R.list(), R.list(), R.list(), R.list())
            do local unused = R.call(simp_Modules__resolve_uses, v_stmts, R.call(P["path_dirname"], R.get(v_args, R.num("0"))), v_ctx) end
            local v_code = R.call(simp_Codegen__gen_program, v_stmts, v_ctx)
            do local unused = R.call(P["unwrap"], R.call(P["write_file"], R.get(v_args, R.num("1")), R.bin("+", R.bin("+", R.bin("+", R.call(simp_Runtime__runtime_bundle), "\n"), v_code), "\n"))) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for main")
end)
do local unused = R.call(simp_main) end
