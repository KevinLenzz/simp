package cli

import (
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/charmbracelet/x/term"
)

func render(w io.Writer, c *command) {
	width, color := 80, false
	if f, ok := w.(*os.File); ok && term.IsTerminal(f.Fd()) {
		_, disabled := os.LookupEnv("NO_COLOR")
		color = !disabled && os.Getenv("TERM") != "dumb"
		if n, _, err := term.GetSize(f.Fd()); err == nil && n > 0 {
			width = n
		}
	}
	renderPage(w, c, width, color)
}

func renderPage(w io.Writer, c *command, width int, color bool) {
	style := func(code, text string) string {
		if !color || text == "" {
			return text
		}
		return "\033[" + code + "m" + text + "\033[0m"
	}
	title := func(s string) string { return style("1;36", s) }
	commandName := func(s string) string { return style("1;32", s) }
	optionName := func(s string) string { return style("1;33", s) }
	argument := func(s string) string { return style("3;35", s) }
	heading := func(s string) { fmt.Fprintf(w, "\n%s\n", title(s)) }
	// Align descriptions by visible text, independent of ANSI sequences.
	row := func(label string, length, indent int, description string) {
		fmt.Fprint(w, "  ", label)
		if width-indent < 34 || length+4 > indent {
			fmt.Fprintln(w)
			indent = 6
			length = -2
		}
		fmt.Fprint(w, strings.Repeat(" ", indent-length-2))
		col := indent
		for _, word := range strings.Fields(description) {
			if col > indent && col+1+len(word) > width {
				fmt.Fprint(w, "\n", strings.Repeat(" ", indent))
				col = indent
			}
			if col > indent {
				fmt.Fprint(w, " ")
				col++
			}
			fmt.Fprint(w, word)
			col += len(word)
		}
		fmt.Fprintln(w)
	}
	fmt.Fprintf(w, "%s  %s\n", title(c.invocation()), c.description)
	heading("Usage")
	usage := func(cmd, args string) { fmt.Fprintln(w, "  "+commandName(cmd)+" "+argument(args)) }
	if c.name == "" {
		usage("simp", "<command> [options]")
	}
	usage(c.invocation(), c.usage)
	if c.name == "" {
		heading("Commands")
		for _, sub := range commands[1:] {
			row(commandName(sub.name), len(sub.name), 14, sub.description)
		}
		row(commandName("help"), 4, 14, "Show help for a command.")
		heading("Compile options")
	} else {
		heading("Options")
	}
	for _, f := range c.flags() {
		short := "    "
		if f.short != "" {
			short = optionName("-"+f.short) + ", "
		}
		long := "--" + f.long
		value := ""
		if f.value != "" {
			value = " " + f.value
		}
		desc := f.description
		if c.name == "build" && f.long == "output" {
			desc = "Directory or bundle/native file. Use - with --bundle for stdout."
		}
		row(short+optionName(long)+argument(value), 4+len(long)+len(value), 26, desc)
	}
	if c.name == "build" {
		heading("Default output")
		row(commandName("Lua"), 3, 12, "target/<lua>/<profile>/{split,bundle}/main.lua")
		row(commandName("Native"), 6, 12, "target/<os>-<arch>/<profile>/<project>")
		fmt.Fprintln(w, "  Lua target: "+optionName("--target")+" > simp.toml > "+argument("luajit"))
	}
	if len(c.examples) > 0 {
		heading("Examples")
		for _, example := range c.examples {
			parts := strings.Fields(example)
			for i, s := range parts {
				switch {
				case i == 0 || i == 1 && lookup(s) != nil:
					parts[i] = commandName(s)
				case strings.HasPrefix(s, "-"):
					parts[i] = optionName(s)
				default:
					parts[i] = argument(s)
				}
			}
			fmt.Fprintln(w, "  "+strings.Join(parts, " "))
		}
	}
}
