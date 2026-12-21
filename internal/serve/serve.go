// Package serve runs the resident Simp language server over stdio.
//
// The server shares the query session of internal/analyze: didOpen and
// didChange update a file input, and only the queries that depend on the edit
// are re-evaluated. Diagnostics are published as protocol.Diagnostic values,
// the same values the command line renderer consumes, and semantic tokens come
// from the syntax tree and the checker instead of a separate highlight query.
package serve

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"

	"go.lsp.dev/protocol"
	"go.lsp.dev/uri"

	"simp/internal/analyze"
	"simp/internal/ast"
	"simp/internal/diag"
	"simp/internal/packages"
)

type rpcEnvelope struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
}

type rpcError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

type rpcResponse struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   *rpcError       `json:"error,omitempty"`
}

type rpcNotification struct {
	JSONRPC string          `json:"jsonrpc"`
	Method  string          `json:"method"`
	Params  json.RawMessage `json:"params,omitempty"`
}

// Server is one language server instance. It is not safe for concurrent use:
// the stdio loop drives it from one goroutine.
type Server struct {
	index   *workspaceIndex
	session *analyze.Session
	w       io.Writer
	docs    map[string]uri.URI
	// workspace holds project source files loaded from disk so unopened
	// modules still resolve and take part in navigation.
	workspace map[string]bool
	// fileRoot maps each workspace source file to its project root.
	fileRoot map[string]string
	// modules maps a module name to its file inside a loaded project.
	modules  map[string]string
	projects map[string]bool
	// projectOrder lists loaded project roots deterministically for scanning.
	projectOrder []string
	// stores and scanned hold per-project diagnostic caches and startup scans.
	stores  map[string]*diagnosticStore
	scanned map[string]bool
	// initialized is set by the initialized notification, after which new
	// projects are scanned immediately instead of waiting.
	initialized bool
	// background diagnosis results are applied on the event loop.
	bgResults chan diagResult
	bgCtx     context.Context
	// opaque holds the dependency and external module aliases of the
	// manifests discovered around the open files.
	opaque map[string]bool
}

// New returns a server that reads from in and writes to out.
func New(in io.Reader, out io.Writer) *Server {
	srv := &Server{
		w:         out,
		docs:      map[string]uri.URI{},
		workspace: map[string]bool{},
		fileRoot:  map[string]string{},
		modules:   map[string]string{},
		projects:  map[string]bool{},
		stores:    map[string]*diagnosticStore{},
		scanned:   map[string]bool{},
		bgResults: make(chan diagResult, 16),
		bgCtx:     context.Background(),
		opaque:    map[string]bool{},
	}
	srv.session = analyze.New(analyze.WithResolver(srv.resolveModule))
	return srv
}

// Run serves the protocol until the client sends exit or closes the input.
// Input reading and background diagnosis both feed the same event loop, so
// server state and protocol writes stay single-threaded.
func Run(ctx context.Context, in io.Reader, out, errOut io.Writer) error {
	srv := New(in, out)
	srv.bgCtx = ctx
	frames := make(chan []byte)
	readErr := make(chan error, 1)
	go func() {
		r := bufio.NewReader(in)
		for {
			frame, err := readFrame(r)
			if err != nil {
				select {
				case readErr <- err:
				case <-ctx.Done():
				}
				return
			}
			select {
			case frames <- frame:
			case <-ctx.Done():
				return
			}
		}
	}()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case err := <-readErr:
			if err == io.EOF {
				return nil
			}
			return err
		case frame := <-frames:
			done, err := srv.handle(frame)
			if err != nil {
				return err
			}
			if done {
				return nil
			}
		case res := <-srv.bgResults:
			if err := srv.applyDiagnostics(res); err != nil {
				return err
			}
		}
	}
}

func (s *Server) handle(frame []byte) (bool, error) {
	var env rpcEnvelope
	if err := json.Unmarshal(frame, &env); err != nil {
		return false, s.respondError(nil, -32700, "parse error")
	}
	isRequest := len(env.ID) > 0
	switch env.Method {
	case protocol.MethodInitialize:
		s.initializeWorkspace(env.Params)
		return false, s.respond(env.ID, s.initializeResult())
	case protocol.MethodInitialized:
		s.initialized = true
		for _, root := range s.projectOrder {
			if err := s.startProjectScan(root); err != nil {
				return false, err
			}
		}
		return false, nil
	case protocol.MethodShutdown:
		return false, s.respond(env.ID, nil)
	case protocol.MethodExit:
		return true, nil
	case protocol.MethodTextDocumentDidOpen:
		if err := s.didOpen(env.Params); err != nil {
			return false, nil
		}
		return false, nil
	case protocol.MethodTextDocumentDidChange:
		if err := s.didChange(env.Params); err != nil {
			return false, nil
		}
		return false, nil
	case protocol.MethodTextDocumentDidClose:
		if err := s.didClose(env.Params); err != nil {
			return false, nil
		}
		return false, nil
	case protocol.MethodTextDocumentSemanticTokensFull:
		res, err := s.semanticTokens(env.Params)
		if err != nil {
			return false, s.respondError(env.ID, -32602, err.Error())
		}
		return false, s.respond(env.ID, res)
	case protocol.MethodTextDocumentDefinition:
		return false, s.request(env.ID, func() (any, error) { return s.definition(env.Params) })
	case protocol.MethodTextDocumentDeclaration:
		return false, s.request(env.ID, func() (any, error) { return s.declaration(env.Params) })
	case protocol.MethodTextDocumentReferences:
		return false, s.request(env.ID, func() (any, error) { return s.references(env.Params) })
	case protocol.MethodTextDocumentDocumentHighlight:
		return false, s.request(env.ID, func() (any, error) { return s.documentHighlight(env.Params) })
	case protocol.MethodTextDocumentHover:
		return false, s.request(env.ID, func() (any, error) { return s.hover(env.Params) })
	case protocol.MethodTextDocumentCompletion:
		return false, s.request(env.ID, func() (any, error) { return s.completion(env.Params) })
	case protocol.MethodTextDocumentSignatureHelp:
		return false, s.request(env.ID, func() (any, error) { return s.signatureHelp(env.Params) })
	case protocol.MethodTextDocumentDocumentSymbol:
		return false, s.request(env.ID, func() (any, error) { return s.documentSymbols(env.Params) })
	case protocol.MethodWorkspaceSymbol:
		return false, s.request(env.ID, func() (any, error) { return s.workspaceSymbols(env.Params) })
	case protocol.MethodTextDocumentPrepareRename:
		return false, s.request(env.ID, func() (any, error) { return s.prepareRename(env.Params) })
	case protocol.MethodTextDocumentRename:
		return false, s.request(env.ID, func() (any, error) { return s.rename(env.Params) })
	case "$/cancelRequest":
		return false, nil
	default:
		if isRequest {
			return false, s.respondError(env.ID, -32601, "method not found: "+env.Method)
		}
		return false, nil
	}
}

// request runs one request handler and turns its error into a JSON-RPC error.
func (s *Server) request(id json.RawMessage, handle func() (any, error)) error {
	res, err := handle()
	if err != nil {
		return s.respondError(id, -32602, err.Error())
	}
	return s.respond(id, res)
}

func (s *Server) initializeResult() *protocol.InitializeResult {
	openClose := true
	change := protocol.TextDocumentSyncKindIncremental
	return &protocol.InitializeResult{
		Capabilities: protocol.ServerCapabilities{
			TextDocumentSync: &protocol.TextDocumentSyncOptions{
				OpenClose: &openClose,
				Change:    &change,
			},
			CompletionProvider: &protocol.CompletionOptions{
				TriggerCharacters: []string{".", "{", ","},
			},
			HoverProvider:             protocol.Boolean(true),
			SignatureHelpProvider:     &protocol.SignatureHelpOptions{TriggerCharacters: []string{"(", ","}},
			DeclarationProvider:       protocol.Boolean(true),
			DefinitionProvider:        protocol.Boolean(true),
			ReferencesProvider:        protocol.Boolean(true),
			DocumentHighlightProvider: protocol.Boolean(true),
			DocumentSymbolProvider:    protocol.Boolean(true),
			WorkspaceSymbolProvider:   protocol.Boolean(true),
			RenameProvider:            protocol.Boolean(true),
			SemanticTokensProvider: &protocol.SemanticTokensOptions{
				Legend: protocol.SemanticTokensLegend{
					TokenTypes:     TokenTypes,
					TokenModifiers: TokenModifiers,
				},
				Full: protocol.Boolean(true),
			},
		},
		ServerInfo: protocol.ServerInfo{
			Name:    "simp",
			Version: protocol.NewOptional("0.1.0"),
		},
	}
}

func (s *Server) didOpen(raw []byte) error {
	s.index = nil
	var p protocol.DidOpenTextDocumentParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return err
	}
	path := p.TextDocument.URI.FsPath()
	s.docs[path] = p.TextDocument.URI
	s.loadManifestOpaque(path)
	loadedRoot := ""
	if p.TextDocument.URI.IsFile() {
		loadedRoot = s.loadProjectForFile(path)
	}
	s.session.SetFile(path, p.TextDocument.Text)
	if err := s.publish(path); err != nil {
		return err
	}
	if s.initialized && loadedRoot != "" {
		return s.startProjectScan(loadedRoot)
	}
	return nil
}

// loadManifestOpaque finds the nearest simp.toml above path and marks its
// dependency and external aliases as opaque for the checker and navigation.
func (s *Server) loadManifestOpaque(path string) {
	dir := filepath.Dir(path)
	for {
		m, err := packages.ReadManifest(dir)
		if err == nil {
			s.addOpaque(manifestAliases(m)...)
			return
		}
		if !os.IsNotExist(err) {
			return
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return
		}
		dir = parent
	}
}

func (s *Server) didChange(raw []byte) error {
	var p protocol.DidChangeTextDocumentParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return err
	}
	path := p.TextDocument.URI.FsPath()
	s.docs[path] = p.TextDocument.URI
	text := s.session.Text(path)
	for _, change := range p.ContentChanges {
		switch c := change.(type) {
		case *protocol.TextDocumentContentChangeWholeDocument:
			text = c.Text
		case *protocol.TextDocumentContentChangePartial:
			text = applyChange(text, c.Range, c.Text)
		}
	}
	s.session.SetFile(path, text)
	return s.publishAll()
}

func (s *Server) didClose(raw []byte) error {
	s.index = nil
	var p protocol.DidCloseTextDocumentParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return err
	}
	path := p.TextDocument.URI.FsPath()
	delete(s.docs, path)
	workspaceFile := s.workspace[path]
	if workspaceFile {
		if data, err := os.ReadFile(path); err == nil {
			s.session.SetFile(path, string(data))
		} else {
			s.session.CloseFile(path)
		}
		// Keep the disk diagnostics of the closed project file stored and
		// visible in the Problems panel instead of clearing them.
		if err := s.publish(path); err != nil {
			return err
		}
		return s.publishAll()
	}
	s.session.CloseFile(path)
	return s.notifyDiagnostics(p.TextDocument.URI, []protocol.Diagnostic{})
}

// publish sends the diagnostics of path, or the ones of every open document
// when path is empty. Dependents of an edited module are republished too.
func (s *Server) publish(path string) error {
	if path == "" {
		return s.publishAll()
	}
	diags := editorDiagnostics(s.session, path)
	out := make([]protocol.Diagnostic, len(diags))
	copy(out, diags)
	if root, ok := s.fileRoot[path]; ok {
		s.recordDiagnostics(root, path, out)
	}
	u := s.docs[path]
	if u == "" {
		u = uri.File(path)
	}
	return s.notifyDiagnostics(u, out)
}

func (s *Server) publishAll() error {
	paths := make([]string, 0, len(s.docs))
	for path := range s.docs {
		paths = append(paths, path)
	}
	sort.Strings(paths)
	for _, path := range paths {
		if err := s.publish(path); err != nil {
			return err
		}
	}
	return nil
}

func (s *Server) semanticTokens(raw []byte) (*protocol.SemanticTokens, error) {
	var p protocol.SemanticTokensParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	path := p.TextDocument.URI.FsPath()
	text := s.session.Text(path)
	src := diag.NewSource(path, text)
	parsed := s.session.Parse(path)
	var file *ast.File
	if parsed != nil && parsed.Source != nil && parsed.Source.Text == text {
		file = parsed.File
	}
	return &protocol.SemanticTokens{Data: SemanticTokens(src, file)}, nil
}

func (s *Server) respond(id json.RawMessage, result any) error {
	if len(id) == 0 {
		id = json.RawMessage("null")
	}
	var raw json.RawMessage
	if result == nil {
		raw = json.RawMessage("null")
	} else {
		b, err := protocol.Marshal(result)
		if err != nil {
			return s.respondError(id, -32603, err.Error())
		}
		raw = json.RawMessage(b)
	}
	payload, err := json.Marshal(rpcResponse{JSONRPC: "2.0", ID: id, Result: raw})
	if err != nil {
		return err
	}
	return writeFrame(s.w, payload)
}

func (s *Server) respondError(id json.RawMessage, code int, message string) error {
	if len(id) == 0 {
		id = json.RawMessage("null")
	}
	payload, err := json.Marshal(rpcResponse{
		JSONRPC: "2.0",
		ID:      id,
		Error:   &rpcError{Code: code, Message: message},
	})
	if err != nil {
		return err
	}
	return writeFrame(s.w, payload)
}

func (s *Server) notify(method string, params any) error {
	raw, err := protocol.Marshal(params)
	if err != nil {
		return err
	}
	payload, err := json.Marshal(rpcNotification{JSONRPC: "2.0", Method: method, Params: raw})
	if err != nil {
		return err
	}
	return writeFrame(s.w, payload)
}

func readFrame(r *bufio.Reader) ([]byte, error) {
	length := -1
	for {
		line, err := r.ReadString('\n')
		if err != nil {
			return nil, err
		}
		line = strings.TrimRight(line, "\r\n")
		if line == "" {
			break
		}
		name, value, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		if strings.EqualFold(strings.TrimSpace(name), "Content-Length") {
			n, err := strconv.Atoi(strings.TrimSpace(value))
			if err != nil || n < 0 {
				return nil, fmt.Errorf("invalid Content-Length %q", value)
			}
			length = n
		}
	}
	if length < 0 {
		return nil, fmt.Errorf("missing Content-Length header")
	}
	buf := make([]byte, length)
	if _, err := io.ReadFull(r, buf); err != nil {
		return nil, err
	}
	return buf, nil
}

func writeFrame(w io.Writer, payload []byte) error {
	header := fmt.Sprintf("Content-Length: %d\r\n\r\n", len(payload))
	buf := make([]byte, 0, len(header)+len(payload))
	buf = append(buf, header...)
	buf = append(buf, payload...)
	_, err := w.Write(buf)
	return err
}

func applyChange(text string, r protocol.Range, repl string) string {
	src := diag.NewSource("", text)
	start := positionOffset(src, r.Start)
	end := positionOffset(src, r.End)
	if start > end {
		start, end = end, start
	}
	if start < 0 {
		start = 0
	}
	if start > len(text) {
		start = len(text)
	}
	if end < 0 {
		end = 0
	}
	if end > len(text) {
		end = len(text)
	}
	if end < start {
		end = start
	}
	return text[:start] + repl + text[end:]
}

func positionOffset(src *diag.Source, p protocol.Position) int {
	line, start, ok := src.Line(p.Line)
	if !ok {
		return len(src.Text)
	}
	col := src.ByteColumn(p.Line, p.Character)
	if col > len(line) {
		col = len(line)
	}
	return start + col
}

func moduleName(path string) string {
	base := filepath.Base(path)
	if base == "mod.simp" {
		return filepath.Base(filepath.Dir(path))
	}
	return strings.TrimSuffix(base, filepath.Ext(base))
}
