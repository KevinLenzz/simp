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
function R.script_path()
    if type(debug) ~= 'table' or type(debug.getinfo) ~= 'function' then return '' end
    local info = debug.getinfo(1, 'S')
    if type(info) ~= 'table' then return '' end
    local source = info.source or ''
    if source:sub(1, 1) == '@' then return source:sub(2) end
    return ''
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
