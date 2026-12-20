package packages

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

func BuildLuaDependency(dir string, d Dependency, outDir, libID string, bundle bool) (luaExpr string, err error) {
	return packageLua(dir, d.Entry, outDir, libID, bundle)
}

var LuaModuleName = regexp.MustCompile(`^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*$`)

func packageLua(dir, entry, outDir, libID string, bundle bool) (string, error) {
	if !fs.ValidPath(entry) || strings.ContainsAny(entry, `\:`) || !strings.HasSuffix(entry, ".lua") {
		return "", fmt.Errorf("invalid Lua entry %q", entry)
	}
	if err := luaNoLink(dir); err != nil {
		return "", err
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return "", err
	}
	defer root.Close()
	// Key loaders by file so aliases such as x and x.init share a cache entry.
	files := []string{entry}
	seen := map[string]bool{entry: true}
	names := map[string]string{}
	var loaders, aliases strings.Builder
	for i := 0; i < len(files); i++ {
		file := files[i]
		if err := luaRegular(root, file); err != nil {
			return "", err
		}
		data, err := root.ReadFile(file)
		if err != nil {
			return "", err
		}
		src := strings.TrimPrefix(string(data), "\ufeff")
		if strings.HasPrefix(src, "#!") {
			src = "--" + src
		}
		fmt.Fprintf(&loaders, "[%q] = function(_ENV,...)\n%s\nend,\n", file, src)
		for _, name := range luaImports(src) {
			if !LuaModuleName.MatchString(name) {
				return "", fmt.Errorf("%s: invalid Lua module %q", file, name)
			}
			if names[name] != "" {
				continue
			}
			base := strings.ReplaceAll(name, ".", "/")
			path := base + ".lua"
			err := luaRegular(root, path)
			if errors.Is(err, fs.ErrNotExist) {
				path = base + "/init.lua"
				err = luaRegular(root, path)
			}
			if err != nil {
				return "", fmt.Errorf("%s: require %q: %w", file, name, err)
			}
			names[name] = path
			fmt.Fprintf(&aliases, "[%q]=%q,\n", name, path)
			if !seen[path] {
				seen[path] = true
				files = append(files, path)
			}
		}
	}
	expr := fmt.Sprintf(luaRepository, loaders.String(), aliases.String(), entry, strings.ReplaceAll(strings.TrimSuffix(entry, ".lua"), "/", "."))
	if bundle {
		return expr, nil
	}
	if !LuaModuleName.MatchString(libID) {
		return "", fmt.Errorf("invalid Lua library ID %q", libID)
	}
	if err := os.MkdirAll(outDir, 0755); err != nil {
		return "", err
	}
	if err := luaNoLink(outDir); err != nil {
		return "", err
	}
	dest := filepath.Join(outDir, libID)
	if err := os.Mkdir(dest, 0755); err != nil && !errors.Is(err, fs.ErrExist) {
		return "", err
	}
	if err := luaNoLink(dest); err != nil {
		return "", err
	}
	target := filepath.Join(dest, "library.lua")
	if err := luaNoLink(target); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return "", err
	}
	tmp, err := os.CreateTemp(dest, ".lua-*")
	if err != nil {
		return "", err
	}
	defer os.Remove(tmp.Name())
	_, err = tmp.WriteString("return " + expr + "\n")
	closeErr := tmp.Close()
	if err != nil {
		return "", err
	}
	if closeErr != nil {
		return "", closeErr
	}
	if err := os.Rename(tmp.Name(), target); err != nil {
		return "", err
	}
	return fmt.Sprintf(`(function()
 local source = debug.getinfo(1, 'S').source
 assert(source:sub(1,1)=='@', 'Lua dependency needs a file source')
 local dir = source:sub(2):match('^(.*[/\\])') or './'
 return assert(loadfile(dir .. %q))()
end)()`, libID+"/library.lua"), nil
}

func luaNoLink(path string) error {
	info, err := os.Lstat(filepath.Clean(path))
	if err != nil {
		return err
	}
	if info.Mode()&fs.ModeSymlink != 0 {
		return fmt.Errorf("Lua symlink not allowed: %s", path)
	}
	return nil
}

func luaRegular(root *os.Root, path string) error {
	for i, ch := range path + "/" {
		if ch != '/' {
			continue
		}
		info, err := root.Lstat(path[:i])
		if err != nil {
			return err
		}
		if info.Mode()&fs.ModeSymlink != 0 {
			return fmt.Errorf("Lua symlink not allowed: %s", path[:i])
		}
		if i == len(path) && !info.Mode().IsRegular() {
			return fmt.Errorf("not a regular Lua file: %s", path)
		}
	}
	return nil
}

// Skip comments and string bodies, including Lua's arbitrary-level long brackets.
var luaToken = regexp.MustCompile(`(?s)\s+|--|\[=*\[|[\w]+|'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|.`)

func luaImports(src string) []string {
	var imports []string
	var prev, before string
	comment := false
	for len(src) > 0 {
		tok := luaToken.FindString(src)
		src = src[len(tok):]
		if tok == "--" {
			if strings.HasPrefix(luaToken.FindString(src), "[") && len(luaToken.FindString(src)) >= 2 {
				comment = true
				continue
			}
			pos := strings.IndexAny(src, "\r\n")
			if pos < 0 {
				break
			}
			src = src[pos:]
			continue
		}
		if strings.TrimSpace(tok) == "" {
			continue
		}
		literal := ""
		isString := false
		if tok[0] == '[' && len(tok) > 1 {
			end := "]" + tok[1:len(tok)-1] + "]"
			literal, src, _ = strings.Cut(src, end)
			if comment {
				comment = false
				continue
			}
			isString = true
		} else if len(tok) > 1 && (tok[0] == '\'' || tok[0] == '"') {
			literal = tok[1 : len(tok)-1]
			isString = true
		}
		if isString && (prev == "require" || before == "require" && prev == "(") {
			imports = append(imports, literal)
		}
		if tok == "require" && (prev == "." || prev == ":") {
			tok = "field"
		}
		before, prev = prev, tok
	}
	return imports
}

// Loaders are arguments, not nested inside the resolver's lexical scope.
const luaRepository = `(function(loaders, names, entry, entryName)
 local cache, busy = {}, {}
 local env = {assert=assert, error=error, ipairs=ipairs, pairs=pairs, next=next,
   pcall=pcall, xpcall=xpcall, print=print, select=select, unpack=unpack,
   tonumber=tonumber, tostring=tostring, type=type, rawequal=rawequal,
   rawget=rawget, rawset=rawset, setmetatable=setmetatable, _VERSION=_VERSION}
 for key, lib in pairs({math=math,string=string,table=table,coroutine=coroutine,bit=bit}) do
   env[key] = {}
   for k,v in pairs(lib) do env[key][k]=v end
 end
 env._G = env
 env.getmetatable = function(v) if type(v)=='table' then return getmetatable(v) end end
 local function run(file,name)
   if cache[file] ~= nil then return cache[file] end
   if busy[file] then error('circular Lua require: '..name) end
   busy[file]=true
   local loader=loaders[file]
   -- Lua 5.1/LuaJIT needs setfenv; 5.2+ uses the lexical _ENV parameter.
   if setfenv then setfenv(loader,env) end
   local ok,value=pcall(loader,env,name)
   busy[file]=nil
   if not ok then error(value,0) end
   if value==nil then value=true end
   cache[file]=value
   return value
 end
 env.require=function(name)
   local file=names[name]
   if not file then error('unknown local Lua module: '..tostring(name)) end
   return run(file,name)
 end
 local value=run(entry,entryName)
 if type(value)=='function' then return {default=value} end
 assert(type(value)=='table','Lua entry must return a table or function')
 return value
end)({
%s},{
%s},%q,%q)`
