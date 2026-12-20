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
