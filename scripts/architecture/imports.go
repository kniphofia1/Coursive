// Parse every production file including platform-specific variants.
package main

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"io/fs"
	"log"
	"path"
	"path/filepath"
	"strconv"
	"strings"
)

const prefix = "github.com/walkerkiller/coursive/daemon/"

func main() {
	graph := map[string][]string{}
	files := token.NewFileSet()
	err := filepath.WalkDir("daemon", func(name string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() && (d.Name() == "testdata" || d.Name() == "testfixture" || d.Name() == "vendor") {
			return filepath.SkipDir
		}
		if !strings.HasSuffix(name, ".go") || strings.HasSuffix(name, "_test.go") {
			return nil
		}
		f, err := parser.ParseFile(files, name, nil, parser.SkipObjectResolution)
		if err != nil {
			return err
		}
		owner := strings.TrimPrefix(path.Dir(filepath.ToSlash(name)), "daemon/")
		switch owner {
		case "internal/library", "internal/spaces", "internal/canvas", "internal/courses", "internal/export", "internal/canvasfiles":
			if err := checkWrites(files, f); err != nil {
				return err
			}
		}
		for _, imp := range f.Imports {
			value, err := strconv.Unquote(imp.Path.Value)
			if err != nil {
				return err
			}
			dep, ok := strings.CutPrefix(value, prefix)
			if !ok {
				continue
			}
			if strings.HasPrefix(dep+"/", "internal/upgrade/") && !strings.HasPrefix(owner+"/", "internal/upgrade/") && owner != "internal/bootstrap" && owner != "internal/upgradecontroller" {
				return fmt.Errorf("%s: upgrade import outside controller", files.Position(imp.Pos()))
			}
			if strings.HasPrefix(dep+"/", "internal/testfixture/") {
				return fmt.Errorf("%s: test fixture imported by runtime", name)
			}
			order := map[string]int{"internal/vault": 1, "internal/spaces": 2, "internal/canvas": 3, "internal/courses": 4, "internal/export": 5, "internal/library": 6}
			if order[owner] != 0 && order[dep] > order[owner] {
				return fmt.Errorf("%s: %s must not import %s", name, owner, dep)
			}
			if dep == "internal/library" && (owner == "internal/canvas" || owner == "internal/spaces" || owner == "internal/export" || owner == "internal/vault" || owner == "internal/canvasfiles") {
				return fmt.Errorf("%s: %s must not import the library facade", files.Position(imp.Pos()), owner)
			}
			graph[owner] = append(graph[owner], dep)
		}
		return nil
	})
	if err != nil {
		log.Fatal(err)
	}
	seen := map[string]bool{}
	var visit func(string, []string)
	visit = func(n string, stack []string) {
		if done, ok := seen[n]; ok {
			if !done {
				log.Fatalf("import cycle: %s", strings.Join(append(stack, n), " -> "))
			}
			return
		}
		seen[n] = false
		for _, dep := range graph[n] {
			visit(dep, append(stack, n))
		}
		seen[n] = true
	}
	for n := range graph {
		visit(n, nil)
	}
	fmt.Printf("Checked %d Go packages.\n", len(seen))
}

// In the storage packages new writes must use checked vault primitives.
// A temporary directory may only be removed if created in this function.
func checkWrites(files *token.FileSet, f *ast.File) error {
	aliases := map[string]string{}
	for _, imp := range f.Imports {
		value, _ := strconv.Unquote(imp.Path.Value)
		name := path.Base(value)
		if imp.Name != nil {
			name = imp.Name.Name
		}
		if name == "." {
			return fmt.Errorf("%s: no dot imports in storage", files.Position(imp.Pos()))
		}
		aliases[name] = value
	}
	var err error
	for _, decl := range f.Decls {
		tmp := map[string]bool{}
		ast.Inspect(decl, func(n ast.Node) bool {
			if err != nil {
				return false
			}
			if a, ok := n.(*ast.AssignStmt); ok && len(a.Rhs) == 1 {
				if c, ok := a.Rhs[0].(*ast.CallExpr); ok {
					if s, ok := c.Fun.(*ast.SelectorExpr); ok && s.Sel.Name == "MkdirTemp" && len(c.Args) == 2 {
						if dir, ok := c.Args[0].(*ast.BasicLit); ok && dir.Value == "\"\"" {
							if id, ok := a.Lhs[0].(*ast.Ident); ok {
								tmp[id.Name] = true
							}
						}
					}
				}
			}
			call, ok := n.(*ast.CallExpr)
			if !ok {
				return true
			}
			s, ok := call.Fun.(*ast.SelectorExpr)
			if !ok {
				return true
			}
			switch s.Sel.Name {
			case "Remove", "RemoveAll", "Create", "CreateTemp", "OpenFile", "WriteFile", "Mkdir", "MkdirAll", "Rename", "Link", "Symlink", "Truncate", "Chmod":
			default:
				return true
			}
			if receiver, ok := s.X.(*ast.Ident); ok {
				pkg := aliases[receiver.Name]
				if strings.HasPrefix(pkg+"/", prefix+"internal/vault/") {
					return true
				}
				if pkg == "os" && s.Sel.Name == "RemoveAll" && len(call.Args) == 1 {
					if name, ok := call.Args[0].(*ast.Ident); ok && tmp[name.Name] {
						return true
					}
				}
			}
			if c, ok := s.X.(*ast.CallExpr); ok {
				if fun, ok := c.Fun.(*ast.SelectorExpr); ok && fun.Sel.Name == "At" {
					if id, ok := fun.X.(*ast.Ident); ok && aliases[id.Name] == prefix+"internal/vault" {
						return true
					}
				}
			}
			err = fmt.Errorf("%s: %s bypasses vault", files.Position(s.Pos()), s.Sel.Name)
			return false
		})
		if err != nil {
			return err
		}
	}
	return nil
}
