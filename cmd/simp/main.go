// Command simp compiles Simp sources to Lua or native executables, checks
// them, serves the language server protocol and manages Git-hosted
// dependencies.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"os"

	"simp/internal/build"
	"simp/internal/cli"
	"simp/internal/diag"
	"simp/internal/packages"
	"simp/internal/serve"
)

func main() {
	ctx := context.Background()
	args := os.Args[1:]
	var err error
	switch {
	case len(args) == 0:
		err = cli.Help(os.Stdout, "")
	case args[0] == "help":
		switch {
		case len(args) == 1 || len(args) == 2 && (args[1] == "-h" || args[1] == "--help"):
			err = cli.Help(os.Stdout, "")
		case len(args) == 2:
			err = cli.Help(os.Stdout, args[1])
		default:
			err = fmt.Errorf("usage: simp help [command]")
		}
	case args[0] == "build":
		err = build.ProjectCLI(ctx, args[1:])
	case args[0] == "check":
		err = build.CheckCLI(args[1:], os.Stdout, os.Stderr)
	case args[0] == "serve":
		var opts cli.Options
		opts, err = cli.Parse("serve", args[1:], os.Stdout)
		if err == nil && len(opts.Args) > 0 {
			err = fmt.Errorf("usage: simp serve [--stdio]")
		}
		if err == nil {
			err = serve.Run(ctx, os.Stdin, os.Stdout, os.Stderr)
		}
	case isPackageCommand(args[0]):
		err = packages.Command(ctx, ".", args)
	default:
		err = build.SingleFileCLI(args)
	}
	switch {
	case err == nil, errors.Is(err, flag.ErrHelp):
	case errors.Is(err, build.ErrUsage):
		os.Exit(2)
	case errors.Is(err, build.ErrDiagnostics):
		os.Exit(1)
	default:
		if _, ok := diag.AsError(err); ok {
			diag.NewRenderer(os.Stderr).RenderError(err)
			os.Exit(1)
		}
		fmt.Fprintln(os.Stderr, "simp:", err)
		os.Exit(1)
	}
}

func isPackageCommand(name string) bool {
	switch name {
	case "init", "add", "sync", "tidy", "vendor":
		return true
	}
	return false
}
